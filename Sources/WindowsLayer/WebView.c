// The webviews, the browser that they share, and the keys that their pages receive.

#include "Handler.h"
#include "WebView2/WebView2.h"
#include <shlwapi.h>
#include <stdio.h>
#include <stdlib.h>

// Microsoft's loader, which finds the browser. A package can't be told where its libraries are, except by the code
// itself.
#if defined(_M_ARM64)
#pragma comment(lib, __FILE__ "/../WebView2/Loader/arm64/WebView2LoaderStatic.lib")
#elif defined(_M_X64)
#pragma comment(lib, __FILE__ "/../WebView2/Loader/x64/WebView2LoaderStatic.lib")
#else
#error "WebView2's loader isn't here for this processor"
#endif

struct WLWebView {
    /// The number of references: the window's, and those of the handlers that WebView2 holds.
    volatile LONG references;
    /// The window's handle.
    HWND window;
    /// The window, or `NULL` once the webview is closed.
    WLWindow *owner;
    /// What the webview calls until it's closed.
    WLWebViewHandlers handlers;
    void *context;
    /// The URLs whose requests are events.
    wchar_t *servedURLs;
    bool drawsBackground;
    bool isVisible;
    /// The webview as a part of its window, or `NULL` while it doesn't exist.
    ICoreWebView2Controller *controller;
    /// The webview as a browser, or `NULL` while it doesn't exist.
    ICoreWebView2 *core;
    /// The page to show, or `NULL` for none.
    wchar_t *url;
    wchar_t *script;
    uint64_t page;
    /// WebView2's identifier of the script in the current page, or `NULL` if the page has none.
    wchar_t *scriptID;
    /// The next webview that waits for the browser.
    struct WLWebView *next;
};

struct WLResourceRequest {
    ICoreWebView2WebResourceRequestedEventArgs *arguments;
    ICoreWebView2Deferral *deferral;
};

// References

void WLWebViewRetain(WLWebView *view) {
    InterlockedIncrement(&view->references);
}

void WLWebViewRelease(WLWebView *view) {
    if (InterlockedDecrement(&view->references) == 0) {
        free(view->servedURLs);
        free(view->url);
        free(view->script);
        free(view->scriptID);
        free(view);
    }
}

/// Whether a webview is closed, so that nothing reaches its context.
static bool isClosed(const WLWebView *view) {
    return !view->owner;
}

/// Passes an event to the webview's handler.
static void emitEvent(WLWebView *view, WLWebViewEvent event) {
    if (!isClosed(view)) {
        event.page = view->page;
        view->handlers.receive(view->context, &event);
    }
}

// Pages

/// Goes to the page's URL.
static void navigate(WLWebView *view) {
    WLCheck(ICoreWebView2_Navigate(view->core, view->url), L"ICoreWebView2.Navigate");
}

/// The page's script was injected.
static void didAddScript(WLHandler *handler, HRESULT status, void *argument) {
    WLWebView *view = handler->view;
    const wchar_t *identifier = argument;
    if (isClosed(view) || !WLCheck(status, L"ICoreWebView2.AddScriptToExecuteOnDocumentCreated")) {
        return;
    }
    if (handler->page != view->page) {
        // Another page took this one's place, and may not have this script.
        ICoreWebView2_RemoveScriptToExecuteOnDocumentCreated(view->core, identifier);
        return;
    }
    view->scriptID = WLCopy(identifier);
    navigate(view);
}

/// Injects the script of the page to show, if it has one, and goes to its URL. Does nothing until the webview exists.
static void loadPage(WLWebView *view) {
    if (!view->core || !view->url) {
        return;
    }
    if (view->scriptID) {
        ICoreWebView2_RemoveScriptToExecuteOnDocumentCreated(view->core, view->scriptID);
        free(view->scriptID);
        view->scriptID = NULL;
    }
    if (!view->script) {
        navigate(view);
        return;
    }
    WLHandler *handler = WLCompletionHandlerCreate(
        &IID_ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler,
        didAddScript,
        view
    );
    handler->page = view->page;
    HRESULT result = ICoreWebView2_AddScriptToExecuteOnDocumentCreated(
        view->core,
        view->script,
        (ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler *)handler
    );
    WLCheck(result, L"ICoreWebView2.AddScriptToExecuteOnDocumentCreated");
    WLHandlerRelease(handler);
}

/// What the functions that don't wait pass to the thread. They hold the webview.
typedef struct {
    WLWebView *view;
    wchar_t *first;
    wchar_t *second;
    uint64_t page;
    WLScriptCompletion completion;
    void *context;
} Call;

/// Leaves a call to the thread.
static void post(WLWork work, Call call) {
    Call *payload = WLNew(Call);
    *payload = call;
    WLWebViewRetain(call.view);
    WLPost(work, payload);
}

/// Frees what's left of a call.
static void freeCall(Call *call) {
    WLWebViewRelease(call->view);
    free(call->first);
    free(call->second);
    free(call);
}

/// Loads a page.
static void load(void *payload) {
    Call *call = payload;
    WLWebView *view = call->view;
    if (!isClosed(view)) {
        free(view->url);
        free(view->script);
        view->url = call->first;
        view->script = call->second;
        view->page = call->page;
        call->first = NULL;
        call->second = NULL;
        loadPage(view);
    }
    freeCall(call);
}

void WLWebViewLoad(WLWebView *view, const uint16_t *url, const uint16_t *script, uint64_t page) {
    post(load, (Call){.view = view, .first = WLCopy(url), .second = WLCopy(script), .page = page});
}

/// Sends a message to the page.
static void postMessage(void *payload) {
    Call *call = payload;
    if (!isClosed(call->view) && call->view->core) {
        HRESULT result = ICoreWebView2_PostWebMessageAsJson(call->view->core, call->first);
        if (FAILED(result)) {
            WLReport(
                WLProblemDebug,
                L"A message could not be delivered to the page: 0x%08X",
                (unsigned)result
            );
        }
    }
    freeCall(call);
}

void WLWebViewPostMessage(WLWebView *view, const uint16_t *json) {
    post(postMessage, (Call){.view = view, .first = WLCopy(json)});
}

/// A script ended.
static void didExecuteScript(WLHandler *handler, HRESULT status, void *argument) {
    handler->completion(handler->context, SUCCEEDED(status) ? argument : NULL);
}

/// A script that will never end, because its page is gone, has no result.
static void endExecuteScript(WLHandler *handler) {
    if (!handler->isDone) {
        handler->completion(handler->context, NULL);
    }
}

/// Runs a script.
static void executeScript(void *payload) {
    Call *call = payload;
    WLWebView *view = call->view;
    if (isClosed(view) || !view->core) {
        call->completion(call->context, NULL);
    }
    else {
        WLHandler *handler = WLCompletionHandlerCreate(
            &IID_ICoreWebView2ExecuteScriptCompletedHandler,
            didExecuteScript,
            view
        );
        handler->completion = call->completion;
        handler->context = call->context;
        handler->end = endExecuteScript;
        HRESULT result = ICoreWebView2_ExecuteScript(
            view->core,
            call->first,
            (ICoreWebView2ExecuteScriptCompletedHandler *)handler
        );
        WLCheck(result, L"ICoreWebView2.ExecuteScript");
        WLHandlerRelease(handler);
    }
    freeCall(call);
}

void WLWebViewExecuteScript(
    WLWebView *view,
    const uint16_t *script,
    WLScriptCompletion completion,
    void *context
) {
    post(executeScript, (Call){.view = view, .first = WLCopy(script), .completion = completion, .context = context});
}

// Printing

/// What ``WLWebViewPrint`` and ``WLWebViewPrintToPDF`` pass to the thread, with copies of their texts.
typedef struct {
    WLWebView *view;
    WLPrintSettings settings;
    /// The path of the PDF file, or `NULL` to print.
    wchar_t *path;
    WLPrintCompletion completion;
    void *context;
} Printing;

/// The browser's settings for printing the way `settings` says, or `NULL` if they can't be made.
static ICoreWebView2PrintSettings *makePrintSettings(const WLPrintSettings *settings, HRESULT *result);

/// Printing ended.
static void didPrint(WLHandler *handler, HRESULT status, void *argument) {
    int32_t printStatus = *(int32_t *)argument;
    WLPrintStatus answer = WLPrintFailed;
    if (SUCCEEDED(status) && printStatus == COREWEBVIEW2_PRINT_STATUS_SUCCEEDED) {
        answer = WLPrintSucceeded;
    }
    else if (SUCCEEDED(status) && printStatus == COREWEBVIEW2_PRINT_STATUS_PRINTER_UNAVAILABLE) {
        answer = WLPrintPrinterUnavailable;
    }
    handler->printCompletion(handler->context, status, answer);
}

/// Printing to a PDF file ended.
static void didPrintToPDF(WLHandler *handler, HRESULT status, void *argument) {
    BOOL isSuccessful = *(int32_t *)argument;
    WLPrintStatus answer = SUCCEEDED(status) && isSuccessful ? WLPrintSucceeded : WLPrintFailed;
    handler->printCompletion(handler->context, status, answer);
}

/// Printing that will never end, because the webview is gone, failed.
static void endPrint(WLHandler *handler) {
    if (!handler->isDone) {
        handler->printCompletion(handler->context, E_ABORT, WLPrintFailed);
    }
}

/// Prints, or prints to a PDF file.
static void print(void *payload) {
    Printing *printing = payload;
    WLWebView *view = printing->view;
    HRESULT result = E_ABORT;
    ICoreWebView2PrintSettings *settings = NULL;
    ICoreWebView2_16 *core = NULL;
    if (!isClosed(view) && view->core) {
        settings = makePrintSettings(&printing->settings, &result);
    }
    if (settings) {
        result = ICoreWebView2_QueryInterface(view->core, &IID_ICoreWebView2_16, (void **)&core);
        WLCheck(result, L"Asking WebView2 for printing");
    }
    if (core) {
        WLHandler *handler = WLNumberCompletionHandlerCreate(
            printing->path ? &IID_ICoreWebView2PrintToPdfCompletedHandler : &IID_ICoreWebView2PrintCompletedHandler,
            printing->path ? didPrintToPDF : didPrint,
            view
        );
        handler->printCompletion = printing->completion;
        handler->context = printing->context;
        handler->end = endPrint;
        if (printing->path) {
            result = ICoreWebView2_16_PrintToPdf(
                core,
                printing->path,
                settings,
                (ICoreWebView2PrintToPdfCompletedHandler *)handler
            );
        }
        else {
            result = ICoreWebView2_16_Print(core, settings, (ICoreWebView2PrintCompletedHandler *)handler);
        }
        if (FAILED(result) && !handler->isDone) {
            // The browser never calls a handler that it refused.
            handler->isDone = true;
            printing->completion(printing->context, result, WLPrintFailed);
        }
        WLHandlerRelease(handler);
        ICoreWebView2_16_Release(core);
    }
    else {
        printing->completion(printing->context, result, WLPrintFailed);
    }
    if (settings) {
        ICoreWebView2PrintSettings_Release(settings);
    }
    WLWebViewRelease(view);
    free((void *)printing->settings.printerName);
    free((void *)printing->settings.pageRanges);
    free(printing->path);
    free(printing);
}

/// Leaves printing to the thread.
static void postPrint(
    WLWebView *view,
    const WLPrintSettings *settings,
    const uint16_t *path,
    WLPrintCompletion completion,
    void *context
) {
    Printing *printing = WLNew(Printing);
    *printing = (Printing){
        .view = view,
        .settings = *settings,
        .path = WLCopy(path),
        .completion = completion,
        .context = context,
    };
    printing->settings.printerName = WLCopy(settings->printerName);
    printing->settings.pageRanges = WLCopy(settings->pageRanges);
    WLWebViewRetain(view);
    WLPost(print, printing);
}

void WLWebViewPrint(WLWebView *view, const WLPrintSettings *settings, WLPrintCompletion completion, void *context) {
    postPrint(view, settings, NULL, completion, context);
}

void WLWebViewPrintToPDF(
    WLWebView *view,
    const uint16_t *path,
    const WLPrintSettings *settings,
    WLPrintCompletion completion,
    void *context
) {
    postPrint(view, settings, path, completion, context);
}

// Editing

/// The keys of the edit commands, and the names that the DevTools protocol gives the commands.
static const struct {
    /// The parameters of `Input.dispatchKeyEvent` that the key and its modifiers have.
    const wchar_t *key;
    /// The name of the command.
    const wchar_t *command;
} editCommands[] = {
    [WLEditUndo] = {L"\"modifiers\":2,\"windowsVirtualKeyCode\":90,\"code\":\"KeyZ\",\"key\":\"z\"", L"undo"},
    [WLEditRedo] = {L"\"modifiers\":2,\"windowsVirtualKeyCode\":89,\"code\":\"KeyY\",\"key\":\"y\"", L"redo"},
    [WLEditCut] = {L"\"modifiers\":2,\"windowsVirtualKeyCode\":88,\"code\":\"KeyX\",\"key\":\"x\"", L"cut"},
    [WLEditCopy] = {L"\"modifiers\":2,\"windowsVirtualKeyCode\":67,\"code\":\"KeyC\",\"key\":\"c\"", L"copy"},
    [WLEditPaste] = {L"\"modifiers\":2,\"windowsVirtualKeyCode\":86,\"code\":\"KeyV\",\"key\":\"v\"", L"paste"},
    [WLEditDelete] = {
        L"\"modifiers\":0,\"windowsVirtualKeyCode\":46,\"code\":\"Delete\",\"key\":\"Delete\"",
        L"delete",
    },
    [WLEditSelectAll] = {
        L"\"modifiers\":2,\"windowsVirtualKeyCode\":65,\"code\":\"KeyA\",\"key\":\"a\"",
        L"selectAll",
    },
};

/// A key event of an edit command was dispatched, or couldn't be.
static void didDispatchEdit(WLHandler *handler, HRESULT status, void *argument) {
    (void)handler;
    (void)argument;
    WLCheck(status, L"Input.dispatchKeyEvent");
}

/// Sends the page a key event through the DevTools protocol.
static void dispatchKeyEvent(WLWebView *view, const wchar_t *parameters) {
    WLHandler *handler = WLCompletionHandlerCreate(
        &IID_ICoreWebView2CallDevToolsProtocolMethodCompletedHandler,
        didDispatchEdit,
        view
    );
    HRESULT result = ICoreWebView2_CallDevToolsProtocolMethod(
        view->core,
        L"Input.dispatchKeyEvent",
        parameters,
        (ICoreWebView2CallDevToolsProtocolMethodCompletedHandler *)handler
    );
    WLCheck(result, L"ICoreWebView2.CallDevToolsProtocolMethod");
    WLHandlerRelease(handler);
}

/// Presses and releases the key of an edit command in the page, with the command, which Chromium does unless the page
/// prevents it.
static void performEdit(void *payload) {
    Call *call = payload;
    WLWebView *view = call->view;
    WLEditCommand command = (WLEditCommand)call->page;
    if (!isClosed(view) && view->core && command < ARRAYSIZE(editCommands)) {
        wchar_t parameters[256];
        swprintf_s(
            parameters,
            ARRAYSIZE(parameters),
            L"{\"type\":\"rawKeyDown\",%ls,\"commands\":[\"%ls\"]}",
            editCommands[command].key,
            editCommands[command].command
        );
        dispatchKeyEvent(view, parameters);
        swprintf_s(parameters, ARRAYSIZE(parameters), L"{\"type\":\"keyUp\",%ls}", editCommands[command].key);
        dispatchKeyEvent(view, parameters);
    }
    freeCall(call);
}

void WLWebViewPerformEdit(WLWebView *view, WLEditCommand command) {
    post(performEdit, (Call){.view = view, .page = (uint64_t)command});
}

// Events

/// The page is about to go elsewhere, or to one of its own sections.
static void navigationStarting(WLHandler *handler, HRESULT status, void *argument) {
    (void)status;
    ICoreWebView2NavigationStartingEventArgs *arguments = argument;
    WLWebView *view = handler->view;
    wchar_t *url = NULL;
    if (isClosed(view) || FAILED(ICoreWebView2NavigationStartingEventArgs_get_Uri(arguments, &url)) || !url) {
        ICoreWebView2NavigationStartingEventArgs_put_Cancel(arguments, TRUE);
        return;
    }
    bool isAllowed = view->handlers.allowsNavigation(view->context, url);
    if (!isAllowed) {
        ICoreWebView2NavigationStartingEventArgs_put_Cancel(arguments, TRUE);
    }
    UINT64 navigation = 0;
    ICoreWebView2NavigationStartingEventArgs_get_NavigationId(arguments, &navigation);
    wchar_t *currentURL = NULL;
    ICoreWebView2_get_Source(view->core, &currentURL);
    emitEvent(view, (WLWebViewEvent){
        .kind = WLWebViewNavigationStarting,
        .navigation = navigation,
        .url = url,
        .currentURL = currentURL,
        .isAllowed = isAllowed,
    });
    CoTaskMemFree(url);
    CoTaskMemFree(currentURL);
}

/// A new document takes the page's place.
static void contentLoading(WLHandler *handler, HRESULT status, void *argument) {
    (void)status;
    ICoreWebView2ContentLoadingEventArgs *arguments = argument;
    UINT64 navigation = 0;
    BOOL isErrorPage = FALSE;
    ICoreWebView2ContentLoadingEventArgs_get_NavigationId(arguments, &navigation);
    ICoreWebView2ContentLoadingEventArgs_get_IsErrorPage(arguments, &isErrorPage);
    emitEvent(handler->view, (WLWebViewEvent){
        .kind = WLWebViewContentLoading,
        .navigation = navigation,
        .isErrorPage = isErrorPage,
    });
}

/// A navigation ended.
static void navigationCompleted(WLHandler *handler, HRESULT status, void *argument) {
    (void)status;
    ICoreWebView2NavigationCompletedEventArgs *arguments = argument;
    UINT64 navigation = 0;
    BOOL isSuccess = FALSE;
    COREWEBVIEW2_WEB_ERROR_STATUS error = COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN;
    ICoreWebView2NavigationCompletedEventArgs_get_NavigationId(arguments, &navigation);
    ICoreWebView2NavigationCompletedEventArgs_get_IsSuccess(arguments, &isSuccess);
    ICoreWebView2NavigationCompletedEventArgs_get_WebErrorStatus(arguments, &error);
    emitEvent(handler->view, (WLWebViewEvent){
        .kind = WLWebViewNavigationCompleted,
        .navigation = navigation,
        .code = error,
        .isSuccess = isSuccess,
        .isCancelled = error == COREWEBVIEW2_WEB_ERROR_STATUS_OPERATION_CANCELED,
    });
}

/// The page's address changed: it went to another page, or changed its own address, as `history.pushState` does.
static void sourceChanged(WLHandler *handler, HRESULT status, void *argument) {
    (void)status;
    (void)argument;
    WLWebView *view = handler->view;
    if (isClosed(view)) {
        return;
    }
    wchar_t *url = NULL;
    ICoreWebView2_get_Source(view->core, &url);
    emitEvent(view, (WLWebViewEvent){.kind = WLWebViewSourceChanged, .url = url && *url ? url : NULL});
    CoTaskMemFree(url);
}

/// The page asked for a new window, which is never created.
static void newWindowRequested(WLHandler *handler, HRESULT status, void *argument) {
    (void)status;
    ICoreWebView2NewWindowRequestedEventArgs *arguments = argument;
    ICoreWebView2NewWindowRequestedEventArgs_put_Handled(arguments, TRUE);
    wchar_t *url = NULL;
    if (SUCCEEDED(ICoreWebView2NewWindowRequestedEventArgs_get_Uri(arguments, &url)) && url) {
        emitEvent(handler->view, (WLWebViewEvent){.kind = WLWebViewNewWindowRequested, .url = url});
    }
    CoTaskMemFree(url);
}

/// The main frame sent a message. WebView2 doesn't report those of the others.
static void webMessageReceived(WLHandler *handler, HRESULT status, void *argument) {
    (void)status;
    ICoreWebView2WebMessageReceivedEventArgs *arguments = argument;
    wchar_t *source = NULL;
    wchar_t *text = NULL;
    wchar_t *json = NULL;
    ICoreWebView2WebMessageReceivedEventArgs_get_Source(arguments, &source);
    // It fails if the message isn't text.
    if (FAILED(ICoreWebView2WebMessageReceivedEventArgs_TryGetWebMessageAsString(arguments, &text))) {
        text = NULL;
        ICoreWebView2WebMessageReceivedEventArgs_get_WebMessageAsJson(arguments, &json);
    }
    emitEvent(handler->view, (WLWebViewEvent){
        .kind = WLWebViewMessageReceived,
        .url = source,
        .text = text,
        .json = json,
    });
    CoTaskMemFree(source);
    CoTaskMemFree(text);
    CoTaskMemFree(json);
}

/// One of the browser's processes ended.
static void processFailed(WLHandler *handler, HRESULT status, void *argument) {
    (void)status;
    COREWEBVIEW2_PROCESS_FAILED_KIND kind = COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED;
    ICoreWebView2ProcessFailedEventArgs_get_ProcessFailedKind((ICoreWebView2ProcessFailedEventArgs *)argument, &kind);
    emitEvent(handler->view, (WLWebViewEvent){
        .kind = WLWebViewProcessFailed,
        .code = kind,
        .isPageLost = kind == COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED
            || kind == COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED,
    });
}

/// The page asked for a URL that the layer's user serves. The browser waits for the answer, without holding the thread.
static void webResourceRequested(WLHandler *handler, HRESULT status, void *argument) {
    (void)status;
    ICoreWebView2WebResourceRequestedEventArgs *arguments = argument;
    WLWebView *view = handler->view;
    ICoreWebView2WebResourceRequest *request = NULL;
    ICoreWebView2Deferral *deferral = NULL;
    if (isClosed(view)
        || !WLCheck(
            ICoreWebView2WebResourceRequestedEventArgs_get_Request(arguments, &request),
            L"ICoreWebView2WebResourceRequestedEventArgs.Request"
        )) {
        return;
    }
    if (WLCheck(
            ICoreWebView2WebResourceRequestedEventArgs_GetDeferral(arguments, &deferral),
            L"ICoreWebView2WebResourceRequestedEventArgs.GetDeferral"
        )) {
        wchar_t *url = NULL;
        wchar_t *method = NULL;
        wchar_t *range = NULL;
        ICoreWebView2WebResourceRequest_get_Uri(request, &url);
        ICoreWebView2WebResourceRequest_get_Method(request, &method);
        // Audio and video ask for parts of their content.
        ICoreWebView2HttpRequestHeaders *headers = NULL;
        if (SUCCEEDED(ICoreWebView2WebResourceRequest_get_Headers(request, &headers))) {
            BOOL hasRange = FALSE;
            if (SUCCEEDED(ICoreWebView2HttpRequestHeaders_Contains(headers, L"Range", &hasRange)) && hasRange) {
                ICoreWebView2HttpRequestHeaders_GetHeader(headers, L"Range", &range);
            }
            ICoreWebView2HttpRequestHeaders_Release(headers);
        }
        WLResourceRequest *resource = WLNew(WLResourceRequest);
        resource->arguments = arguments;
        resource->deferral = deferral;
        ICoreWebView2WebResourceRequestedEventArgs_AddRef(arguments);
        emitEvent(view, (WLWebViewEvent){
            .kind = WLWebViewResourceRequested,
            .url = url,
            .method = method,
            .range = range,
            .request = resource,
        });
        CoTaskMemFree(url);
        CoTaskMemFree(method);
        CoTaskMemFree(range);
    }
    ICoreWebView2WebResourceRequest_Release(request);
}

/// A key went down or up while the page has the keyboard. The window's menu bar has it first: the shortcuts choose
/// their items, and Alt, F10 and the mnemonics open it, and then the page doesn't receive the key.
static void acceleratorKeyPressed(WLHandler *handler, HRESULT status, void *argument) {
    (void)status;
    ICoreWebView2AcceleratorKeyPressedEventArgs *arguments = argument;
    WLWebView *view = handler->view;
    COREWEBVIEW2_KEY_EVENT_KIND kind = COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN;
    UINT key = 0;
    if (isClosed(view)
        || FAILED(ICoreWebView2AcceleratorKeyPressedEventArgs_get_KeyEventKind(arguments, &kind))
        || FAILED(ICoreWebView2AcceleratorKeyPressedEventArgs_get_VirtualKey(arguments, &key))) {
        return;
    }
    bool isDown = kind == COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN || kind == COREWEBVIEW2_KEY_EVENT_KIND_SYSTEM_KEY_DOWN;
    bool isSystemKey = kind == COREWEBVIEW2_KEY_EVENT_KIND_SYSTEM_KEY_DOWN
        || kind == COREWEBVIEW2_KEY_EVENT_KIND_SYSTEM_KEY_UP;
    if (WLWindowHandleKey(view->owner, key, isDown, isSystemKey, true)) {
        ICoreWebView2AcceleratorKeyPressedEventArgs_put_Handled(arguments, TRUE);
    }
}

/// Listens to the keys that the page receives, which never reach the window, until the webview is destroyed.
static void listenToKeys(WLWebView *view) {
    WLHandler *handler = WLEventHandlerCreate(
        &IID_ICoreWebView2AcceleratorKeyPressedEventHandler,
        acceleratorKeyPressed,
        view
    );
    EventRegistrationToken token;
    WLCheck(
        ICoreWebView2Controller_add_AcceleratorKeyPressed(
            view->controller,
            (ICoreWebView2AcceleratorKeyPressedEventHandler *)handler,
            &token
        ),
        L"ICoreWebView2Controller.add_AcceleratorKeyPressed"
    );
    WLHandlerRelease(handler);
}

// Creation

/// The browser that the webviews share, or `NULL` while it doesn't exist.
static ICoreWebView2Environment *environment;
/// Why the browser can't be created.
static HRESULT environmentResult = S_OK;
/// Whether the browser is being created.
static bool isEnvironmentStarting;
/// The first of the webviews that wait for the browser, in the order they were created. They're held.
static WLWebView *firstWaiting;

/// Listens to an event of a webview until it's destroyed.
#define LISTEN(Event, body)                                                                                            \
    do {                                                                                                               \
        WLHandler *handler = WLEventHandlerCreate(&IID_ICoreWebView2##Event##EventHandler, body, view);                \
        EventRegistrationToken token;                                                                                  \
        WLCheck(                                                                                                       \
            ICoreWebView2_add_##Event(view->core, (ICoreWebView2##Event##EventHandler *)handler, &token),              \
            L"ICoreWebView2.add_" #Event                                                                               \
        );                                                                                                             \
        WLHandlerRelease(handler);                                                                                     \
    } while (0)

/// Listens to the webview's events until it's destroyed.
static void listen(WLWebView *view) {
    LISTEN(NavigationStarting, navigationStarting);
    LISTEN(ContentLoading, contentLoading);
    LISTEN(NavigationCompleted, navigationCompleted);
    LISTEN(NewWindowRequested, newWindowRequested);
    LISTEN(WebMessageReceived, webMessageReceived);
    LISTEN(ProcessFailed, processFailed);
    LISTEN(SourceChanged, sourceChanged);
    LISTEN(WebResourceRequested, webResourceRequested);
    HRESULT result = ICoreWebView2_AddWebResourceRequestedFilter(
        view->core,
        view->servedURLs,
        COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL
    );
    WLCheck(result, L"ICoreWebView2.AddWebResourceRequestedFilter");
}

/// Turns off what belongs to a browser rather than to an application: the status bar and zooming.
static void applySettings(ICoreWebView2 *core) {
    ICoreWebView2Settings *settings = NULL;
    if (!WLCheck(ICoreWebView2_get_Settings(core, &settings), L"ICoreWebView2.Settings")) {
        return;
    }
    ICoreWebView2Settings_put_IsStatusBarEnabled(settings, FALSE);
    ICoreWebView2Settings_put_IsZoomControlEnabled(settings, FALSE);
    ICoreWebView2Settings5 *newer = NULL;
    if (SUCCEEDED(ICoreWebView2Settings_QueryInterface(settings, &IID_ICoreWebView2Settings5, (void **)&newer))) {
        ICoreWebView2Settings5_put_IsPinchZoomEnabled(newer, FALSE);
        ICoreWebView2Settings5_Release(newer);
    }
    ICoreWebView2Settings_Release(settings);
}

/// Lets the window's background show wherever the page doesn't paint.
static void stopDrawingBackground(ICoreWebView2Controller *controller) {
    ICoreWebView2Controller2 *newer = NULL;
    HRESULT result = ICoreWebView2Controller_QueryInterface(
        controller,
        &IID_ICoreWebView2Controller2,
        (void **)&newer
    );
    if (WLCheck(result, L"Asking WebView2 for a transparent background")) {
        COREWEBVIEW2_COLOR transparent = {0};
        WLCheck(
            ICoreWebView2Controller2_put_DefaultBackgroundColor(newer, transparent),
            L"ICoreWebView2Controller2.DefaultBackgroundColor"
        );
        ICoreWebView2Controller2_Release(newer);
    }
}

/// Reports that a webview can't be created.
static void fail(WLWebView *view, HRESULT result) {
    emitEvent(view, (WLWebViewEvent){.kind = WLWebViewFailed, .result = result});
}

/// The webview was created: prepares it, and loads the page that waits for it.
static void didCreateController(WLHandler *handler, HRESULT status, void *argument) {
    WLWebView *view = handler->view;
    ICoreWebView2Controller *controller = argument;
    if (isClosed(view)) {
        // A window that closed meanwhile also makes it fail, and that's expected.
        if (controller) {
            ICoreWebView2Controller_Close(controller);
        }
        return;
    }
    ICoreWebView2 *core = NULL;
    HRESULT result = FAILED(status) ? status : E_FAIL;
    if (controller) {
        result = ICoreWebView2Controller_get_CoreWebView2(controller, &core);
    }
    if (!core) {
        fail(view, result);
        return;
    }
    ICoreWebView2Controller_AddRef(controller);
    view->controller = controller;
    view->core = core;
    applySettings(core);
    listen(view);
    listenToKeys(view);
    if (!view->drawsBackground) {
        stopDrawingBackground(controller);
    }
    WLWebViewFill(view);
    WLWindowRaiseEdges(view->owner);
    ICoreWebView2Controller_put_IsVisible(controller, view->isVisible);
    loadPage(view);
}

/// Starts creating a webview in the browser.
static void createController(WLWebView *view) {
    if (isClosed(view)) {
        return;
    }
    WLHandler *handler = WLCompletionHandlerCreate(
        &IID_ICoreWebView2CreateCoreWebView2ControllerCompletedHandler,
        didCreateController,
        view
    );
    HRESULT result = ICoreWebView2Environment_CreateCoreWebView2Controller(
        environment,
        view->window,
        (ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *)handler
    );
    if (FAILED(result)) {
        fail(view, result);
    }
    WLHandlerRelease(handler);
}

/// The browser was created, or can't be: goes on with the webviews that wait for it.
static void finishEnvironment(HRESULT result, ICoreWebView2Environment *created) {
    isEnvironmentStarting = false;
    environmentResult = result;
    if (created) {
        ICoreWebView2Environment_AddRef(created);
        environment = created;
    }
    WLWebView *view = firstWaiting;
    firstWaiting = NULL;
    while (view) {
        WLWebView *next = view->next;
        view->next = NULL;
        if (environment) {
            createController(view);
        }
        else {
            fail(view, result);
        }
        WLWebViewRelease(view);
        view = next;
    }
}

/// The browser was created, or can't be.
static void didCreateEnvironment(WLHandler *handler, HRESULT status, void *argument) {
    (void)handler;
    finishEnvironment(FAILED(status) || argument ? status : E_FAIL, argument);
}

/// Starts creating the browser, if it isn't being created already.
static void startEnvironment(const wchar_t *dataFolder) {
    if (isEnvironmentStarting) {
        return;
    }
    isEnvironmentStarting = true;
    WLHandler *handler = WLCompletionHandlerCreate(
        &IID_ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler,
        didCreateEnvironment,
        NULL
    );
    HRESULT result = CreateCoreWebView2EnvironmentWithOptions(
        NULL,
        dataFolder,
        NULL,
        (ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *)handler
    );
    WLHandlerRelease(handler);
    if (FAILED(result) && isEnvironmentStarting) {
        finishEnvironment(result, NULL);
    }
}

/// What ``WLWebViewCreate`` passes to the thread.
typedef struct {
    WLWindow *window;
    const WLWebViewOptions *options;
    const WLWebViewHandlers *handlers;
    void *context;
    WLWebView *view;
} Creation;

/// Creates a webview.
static void create(void *payload) {
    Creation *creation = payload;
    WLWindow *window = creation->window;
    if (window->webView) {
        return;
    }
    WLWebView *view = WLNew(WLWebView);
    view->references = 1;
    view->window = window->handle;
    view->owner = window;
    view->handlers = *creation->handlers;
    view->context = creation->context;
    view->servedURLs = WLCopy(creation->options->servedURLs);
    view->drawsBackground = creation->options->drawsBackground;
    // A page that loads in a hidden window, which is shown afterwards, isn't slowed down.
    view->isVisible = true;
    window->webView = view;
    creation->view = view;
    if (environment) {
        createController(view);
        return;
    }
    if (FAILED(environmentResult)) {
        fail(view, environmentResult);
        return;
    }
    WLWebViewRetain(view);
    WLWebView **link = &firstWaiting;
    while (*link) {
        link = &(*link)->next;
    }
    *link = view;
    startEnvironment(creation->options->dataFolder);
}

WLWebView *WLWebViewCreate(
    WLWindow *window,
    const WLWebViewOptions *options,
    const WLWebViewHandlers *handlers,
    void *context
) {
    Creation creation = {.window = window, .options = options, .handlers = handlers, .context = context};
    WLRun(create, &creation);
    return creation.view;
}

void WLWebViewClose(WLWebView *view) {
    if (view->controller) {
        WLCheck(ICoreWebView2Controller_Close(view->controller), L"ICoreWebView2Controller.Close");
        ICoreWebView2Controller_Release(view->controller);
        view->controller = NULL;
    }
    if (view->core) {
        ICoreWebView2_Release(view->core);
        view->core = NULL;
    }
    view->owner = NULL;
    view->handlers.release(view->context);
    WLWebViewRelease(view);
}

// Print settings

static ICoreWebView2PrintSettings *makePrintSettings(const WLPrintSettings *settings, HRESULT *result) {
    ICoreWebView2Environment6 *newer = NULL;
    *result = environment ? ICoreWebView2Environment_QueryInterface(
                                environment,
                                &IID_ICoreWebView2Environment6,
                                (void **)&newer
                            )
                          : E_ABORT;
    if (!WLCheck(*result, L"Asking WebView2 for print settings")) {
        return NULL;
    }
    ICoreWebView2PrintSettings *made = NULL;
    *result = ICoreWebView2Environment6_CreatePrintSettings(newer, &made);
    ICoreWebView2Environment6_Release(newer);
    if (!WLCheck(*result, L"ICoreWebView2Environment6.CreatePrintSettings")) {
        return NULL;
    }
    ICoreWebView2PrintSettings_put_Orientation(
        made,
        settings->orientation == WLPrintOrientationLandscape ? COREWEBVIEW2_PRINT_ORIENTATION_LANDSCAPE
                                                             : COREWEBVIEW2_PRINT_ORIENTATION_PORTRAIT
    );
    ICoreWebView2PrintSettings_put_ScaleFactor(made, settings->scaleFactor);
    ICoreWebView2PrintSettings_put_ShouldPrintBackgrounds(made, settings->printsBackgrounds);
    ICoreWebView2PrintSettings_put_ShouldPrintHeaderAndFooter(made, settings->printsHeaderAndFooter);
    if (settings->paperWidth > 0 && settings->paperHeight > 0) {
        ICoreWebView2PrintSettings_put_PageWidth(made, settings->paperWidth);
        ICoreWebView2PrintSettings_put_PageHeight(made, settings->paperHeight);
    }
    ICoreWebView2PrintSettings2 *more = NULL;
    if (FAILED(ICoreWebView2PrintSettings_QueryInterface(made, &IID_ICoreWebView2PrintSettings2, (void **)&more))) {
        // An older browser prints with the default printer and its settings.
        return made;
    }
    if (settings->paperWidth > 0 && settings->paperHeight > 0) {
        ICoreWebView2PrintSettings2_put_MediaSize(more, COREWEBVIEW2_PRINT_MEDIA_SIZE_CUSTOM);
    }
    if (settings->printerName) {
        ICoreWebView2PrintSettings2_put_PrinterName(more, settings->printerName);
    }
    if (settings->pageRanges) {
        ICoreWebView2PrintSettings2_put_PageRanges(more, settings->pageRanges);
    }
    ICoreWebView2PrintSettings2_put_Copies(more, settings->copies > 0 ? settings->copies : 1);
    ICoreWebView2PrintSettings2_put_Collation(
        more,
        settings->collates ? COREWEBVIEW2_PRINT_COLLATION_COLLATED : COREWEBVIEW2_PRINT_COLLATION_UNCOLLATED
    );
    static const COREWEBVIEW2_PRINT_DUPLEX duplexes[] = {
        [WLPrintDuplexDefault] = COREWEBVIEW2_PRINT_DUPLEX_DEFAULT,
        [WLPrintDuplexOneSided] = COREWEBVIEW2_PRINT_DUPLEX_ONE_SIDED,
        [WLPrintDuplexLongEdge] = COREWEBVIEW2_PRINT_DUPLEX_TWO_SIDED_LONG_EDGE,
        [WLPrintDuplexShortEdge] = COREWEBVIEW2_PRINT_DUPLEX_TWO_SIDED_SHORT_EDGE,
    };
    ICoreWebView2PrintSettings2_put_Duplex(more, duplexes[settings->duplex]);
    static const COREWEBVIEW2_PRINT_COLOR_MODE colors[] = {
        [WLPrintColorDefault] = COREWEBVIEW2_PRINT_COLOR_MODE_DEFAULT,
        [WLPrintColorColor] = COREWEBVIEW2_PRINT_COLOR_MODE_COLOR,
        [WLPrintColorGrayscale] = COREWEBVIEW2_PRINT_COLOR_MODE_GRAYSCALE,
    };
    ICoreWebView2PrintSettings2_put_ColorMode(more, colors[settings->color]);
    ICoreWebView2PrintSettings2_Release(more);
    return made;
}

// The window

void WLWebViewFill(WLWebView *view) {
    if (view->controller) {
        RECT bounds = {0};
        GetClientRect(view->window, &bounds);
        ICoreWebView2Controller_put_Bounds(view->controller, bounds);
    }
}

void WLWebViewParentMoved(WLWebView *view) {
    if (view->controller) {
        ICoreWebView2Controller_NotifyParentWindowPositionChanged(view->controller);
    }
}

void WLWebViewSetVisible(WLWebView *view, bool isVisible) {
    view->isVisible = isVisible;
    if (view->controller) {
        // A page that can't be seen does less work.
        ICoreWebView2Controller_put_IsVisible(view->controller, isVisible);
    }
}

void WLWebViewTakeFocus(WLWebView *view) {
    if (view->controller) {
        ICoreWebView2Controller_MoveFocus(view->controller, COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
    }
}

// Requests

/// What the answer to a request passes to the thread.
typedef struct {
    WLResourceRequest *request;
    int32_t status;
    wchar_t *reason;
    wchar_t *headers;
    IStream *body;
    bool isAbandoned;
} Answer;

/// Answers a request.
static void answerRequest(void *payload) {
    Answer *answer = payload;
    WLResourceRequest *request = answer->request;
    if (!answer->isAbandoned && environment) {
        ICoreWebView2WebResourceResponse *response = NULL;
        HRESULT result = ICoreWebView2Environment_CreateWebResourceResponse(
            environment,
            answer->body,
            answer->status,
            answer->reason,
            answer->headers,
            &response
        );
        if (WLCheck(result, L"ICoreWebView2Environment.CreateWebResourceResponse")) {
            WLCheck(
                ICoreWebView2WebResourceRequestedEventArgs_put_Response(request->arguments, response),
                L"ICoreWebView2WebResourceRequestedEventArgs.Response"
            );
            ICoreWebView2WebResourceResponse_Release(response);
        }
    }
    ICoreWebView2Deferral_Complete(request->deferral);
    ICoreWebView2Deferral_Release(request->deferral);
    ICoreWebView2WebResourceRequestedEventArgs_Release(request->arguments);
    if (answer->body) {
        IStream_Release(answer->body);
    }
    free(answer->reason);
    free(answer->headers);
    free(request);
    free(answer);
}

void WLResourceRequestRespond(
    WLResourceRequest *request,
    int32_t status,
    const uint16_t *reason,
    const uint16_t *headers,
    const uint8_t *body,
    size_t count
) {
    Answer *answer = WLNew(Answer);
    answer->request = request;
    answer->status = status;
    answer->reason = WLCopy(reason);
    answer->headers = WLCopy(headers);
    // It's copied here, while the thread does something else.
    answer->body = SHCreateMemStream(body, (UINT)count);
    WLPost(answerRequest, answer);
}

void WLResourceRequestAbandon(WLResourceRequest *request) {
    Answer *answer = WLNew(Answer);
    answer->request = request;
    answer->isAbandoned = true;
    WLPost(answerRequest, answer);
}
