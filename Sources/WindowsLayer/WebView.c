// WebView2 integration, shared browser environment management, and keyboard accelerator routing.

#include "Handler.h"
#include "WebView2/WebView2.h"
#include <shlwapi.h>
#include <stdio.h>
#include <stdlib.h>

// Link the static WebView2 loader directly via `#pragma comment(lib, ...)` because SwiftPM C targets cannot specify
// architecture-specific library search paths in `Package.swift`.
#if defined(_M_ARM64)
#pragma comment(lib, __FILE__ "/../WebView2/Loader/arm64/WebView2LoaderStatic.lib")
#elif defined(_M_X64)
#pragma comment(lib, __FILE__ "/../WebView2/Loader/x64/WebView2LoaderStatic.lib")
#else
#error "WebView2's loader isn't here for this processor"
#endif

struct WLWebView {
    /// Reference count: 1 for the owner window plus 1 per active WebView2 handler.
    volatile LONG references;
    /// Parent window `HWND`.
    HWND window;
    /// Parent window, or `NULL` once the webview is closed.
    WLWindow *owner;
    /// Caller callbacks invoked while the webview is open.
    WLWebViewHandlers handlers;
    void *context;
    /// URL wildcard pattern whose requests emit ``WLWebViewResourceRequested``.
    wchar_t *servedURLs;
    bool drawsBackground;
    /// Whether WebView2's background is `backgroundColor` instead of white (when `drawsBackground` is `true`).
    bool hasBackgroundColor;
    /// Colour of WebView2's background, as `0xRRGGBB`.
    uint32_t backgroundColor;
    /// Whether the user can open the developer tools.
    bool isInspectable;
    /// Whether the parent window is shown and not minimised.
    bool isVisible;
    /// Whether the webview is hidden by ``WLWebViewSetHidden``, whatever the parent window's visibility.
    bool isHidden;
    /// WebView2 controller interface, or `NULL` until created.
    ICoreWebView2Controller *controller;
    /// WebView2 core browser interface, or `NULL` until created.
    ICoreWebView2 *core;
    /// Current target URL, or `NULL` before first load.
    wchar_t *url;
    wchar_t *script;
    uint64_t page;
    /// WebView2 identifier for the injected document-start script on the current page, or `NULL`.
    wchar_t *scriptID;
    /// Next webview queued while waiting for the shared `ICoreWebView2Environment`.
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

/// Returns `true` if `view` has been closed (preventing further callbacks into `view->context`).
static bool isClosed(const WLWebView *view) {
    return !view->owner;
}

/// Dispatches an event to `view`'s handler, tagged with the current page sequence number.
static void emitEvent(WLWebView *view, WLWebViewEvent event) {
    if (!isClosed(view)) {
        event.page = view->page;
        view->handlers.receive(view->context, &event);
    }
}

// Page loading

/// Navigates the core webview to `view->url`.
static void navigate(WLWebView *view) {
    WLCheck(ICoreWebView2_Navigate(view->core, view->url), L"ICoreWebView2.Navigate");
}

/// Completion callback after adding the document-start script; navigates to `view->url` if the page hasn't changed.
static void didAddScript(WLHandler *handler, HRESULT status, void *argument) {
    WLWebView *view = handler->view;
    const wchar_t *identifier = argument;
    if (isClosed(view) || !WLCheck(status, L"ICoreWebView2.AddScriptToExecuteOnDocumentCreated")) {
        return;
    }
    if (handler->page != view->page) {
        // A newer page load superseded this one; remove the stale script.
        ICoreWebView2_RemoveScriptToExecuteOnDocumentCreated(view->core, identifier);
        return;
    }
    view->scriptID = WLCopy(identifier);
    navigate(view);
}

/// Registers `view->script` (if any) and navigates to `view->url`. No-op until the controller is ready.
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

/// Asynchronous call payload posted to the windows thread (retains `view`).
typedef struct {
    WLWebView *view;
    wchar_t *first;
    wchar_t *second;
    uint64_t page;
    WLScriptCompletion completion;
    void *context;
} Call;

/// Retains `call.view` and posts `work` to the windows thread.
static void post(WLWork work, Call call) {
    Call *payload = WLNew(Call);
    *payload = call;
    WLWebViewRetain(call.view);
    WLPost(work, payload);
}

/// Releases the retained webview and frees a `Call` payload.
static void freeCall(Call *call) {
    WLWebViewRelease(call->view);
    free(call->first);
    free(call->second);
    free(call);
}

/// Stores the pending URL/script/page on `view` and starts loading it.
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

/// Posts a JSON message to the page on the windows thread.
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

/// Completion callback for `ExecuteScript`.
static void didExecuteScript(WLHandler *handler, HRESULT status, void *argument) {
    handler->completion(handler->context, SUCCEEDED(status) ? argument : NULL);
}

/// Ensures `completion` is called with `NULL` if the handler is released before executing (e.g. webview closed).
static void endExecuteScript(WLHandler *handler) {
    if (!handler->isDone) {
        handler->completion(handler->context, NULL);
    }
}

/// Executes a JavaScript snippet in the page.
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

/// Asynchronous print or PDF-export request carrying copied strings.
typedef struct {
    WLWebView *view;
    WLPrintSettings settings;
    /// Output PDF path, or `NULL` to print to a physical printer.
    wchar_t *path;
    WLPrintCompletion completion;
    void *context;
} Printing;

/// Creates an `ICoreWebView2PrintSettings` configured from `settings`, or returns `NULL` on failure.
static ICoreWebView2PrintSettings *makePrintSettings(const WLPrintSettings *settings, HRESULT *result);

/// Completion callback for `ICoreWebView2_16::Print`.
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

/// Completion callback for `ICoreWebView2_16::PrintToPdf`.
static void didPrintToPDF(WLHandler *handler, HRESULT status, void *argument) {
    BOOL isSuccessful = *(int32_t *)argument;
    WLPrintStatus answer = SUCCEEDED(status) && isSuccessful ? WLPrintSucceeded : WLPrintFailed;
    handler->printCompletion(handler->context, status, answer);
}

/// Ensures `printCompletion` is called with failure if the webview closes before printing completes.
static void endPrint(WLHandler *handler) {
    if (!handler->isDone) {
        handler->printCompletion(handler->context, E_ABORT, WLPrintFailed);
    }
}

/// Executes a print or PDF-export request on the windows thread.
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
            // WebView2 does not invoke the completion handler if the initiating call itself failed synchronously.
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

/// Queues a print or PDF-export request on the windows thread.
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

// Editing commands

/// DevTools `Input.dispatchKeyEvent` parameters and Chromium editing command names for ``WLEditCommand``.
static const struct {
    /// JSON key-event parameters (excluding `type` and `commands`).
    const wchar_t *key;
    /// Chromium editing command name.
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

/// Completion callback for `Input.dispatchKeyEvent`.
static void didDispatchEdit(WLHandler *handler, HRESULT status, void *argument) {
    (void)handler;
    (void)argument;
    WLCheck(status, L"Input.dispatchKeyEvent");
}

/// Sends a single synthetic key event to the page via the Chrome DevTools Protocol.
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

/// Dispatches key-down (with editing command) and key-up events so the page sees the key and can `preventDefault()`,
/// otherwise Chromium executes the editing command.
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

/// Shows the webview only while its parent window is visible and the webview isn't hidden.
static void applyVisibility(WLWebView *view) {
    if (view->controller) {
        // Allows Chromium to throttle rendering work when the window is hidden or minimised.
        ICoreWebView2Controller_put_IsVisible(view->controller, view->isVisible && !view->isHidden);
    }
}

/// Stores whether the webview is hidden and applies it.
static void setHidden(void *payload) {
    Call *call = payload;
    WLWebView *view = call->view;
    if (!isClosed(view)) {
        view->isHidden = call->page != 0;
        applyVisibility(view);
    }
    freeCall(call);
}

void WLWebViewSetHidden(WLWebView *view, bool isHidden) {
    post(setHidden, (Call){.view = view, .page = isHidden ? 1 : 0});
}

// WebView2 events

/// Handles `NavigationStarting` (synchronously checking `allowsNavigation` and cancelling if disallowed).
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

/// Handles `ContentLoading` when a new document starts loading.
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

/// Handles `NavigationCompleted`.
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

/// Handles `SourceChanged` when the document URL changes (including via `history.pushState`).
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

/// Handles `NewWindowRequested`, suppressing popup creation and forwarding the URL to the handler.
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

/// Returns the paths of the objects that came with a message as additional objects, which a page passes to
/// `postMessageWithAdditionalObjects`, in order, each `NULL` for an object that isn't an `ICoreWebView2File` or has no
/// path, and sets `count`; returns `NULL` if none came or the WebView2 Runtime predates additional objects. The caller
/// frees each path with `CoTaskMemFree` and the array with `free`.
static wchar_t **messageFiles(ICoreWebView2WebMessageReceivedEventArgs *arguments, size_t *count) {
    *count = 0;
    ICoreWebView2WebMessageReceivedEventArgs2 *newer = NULL;
    if (FAILED(ICoreWebView2WebMessageReceivedEventArgs_QueryInterface(
            arguments, &IID_ICoreWebView2WebMessageReceivedEventArgs2, (void **)&newer
        ))) {
        return NULL;
    }
    ICoreWebView2ObjectCollectionView *objects = NULL;
    HRESULT result = ICoreWebView2WebMessageReceivedEventArgs2_get_AdditionalObjects(newer, &objects);
    ICoreWebView2WebMessageReceivedEventArgs2_Release(newer);
    UINT32 total = 0;
    if (FAILED(result) || !objects || FAILED(ICoreWebView2ObjectCollectionView_get_Count(objects, &total)) || !total) {
        if (objects) {
            ICoreWebView2ObjectCollectionView_Release(objects);
        }
        return NULL;
    }
    wchar_t **paths = WLAllocate(total * sizeof(wchar_t *));
    for (UINT32 index = 0; index < total; index++) {
        IUnknown *object = NULL;
        ICoreWebView2File *file = NULL;
        if (SUCCEEDED(ICoreWebView2ObjectCollectionView_GetValueAtIndex(objects, index, &object)) && object
            && SUCCEEDED(IUnknown_QueryInterface(object, &IID_ICoreWebView2File, (void **)&file))) {
            if (FAILED(ICoreWebView2File_get_Path(file, &paths[index])) || (paths[index] && !paths[index][0])) {
                CoTaskMemFree(paths[index]);
                paths[index] = NULL;
            }
            ICoreWebView2File_Release(file);
        }
        if (object) {
            IUnknown_Release(object);
        }
    }
    ICoreWebView2ObjectCollectionView_Release(objects);
    *count = total;
    return paths;
}

/// Handles `WebMessageReceived` from the main frame (WebView2 ignores messages from subframes by default).
static void webMessageReceived(WLHandler *handler, HRESULT status, void *argument) {
    (void)status;
    ICoreWebView2WebMessageReceivedEventArgs *arguments = argument;
    wchar_t *source = NULL;
    wchar_t *text = NULL;
    wchar_t *json = NULL;
    ICoreWebView2WebMessageReceivedEventArgs_get_Source(arguments, &source);
    // `TryGetWebMessageAsString` fails when the posted message is not a plain string.
    if (FAILED(ICoreWebView2WebMessageReceivedEventArgs_TryGetWebMessageAsString(arguments, &text))) {
        text = NULL;
        ICoreWebView2WebMessageReceivedEventArgs_get_WebMessageAsJson(arguments, &json);
    }
    size_t fileCount = 0;
    wchar_t **files = messageFiles(arguments, &fileCount);
    emitEvent(handler->view, (WLWebViewEvent){
        .kind = WLWebViewMessageReceived,
        .url = source,
        .text = text,
        .json = json,
        .files = (const uint16_t *const *)files,
        .fileCount = fileCount,
    });
    CoTaskMemFree(source);
    CoTaskMemFree(text);
    CoTaskMemFree(json);
    for (size_t index = 0; index < fileCount; index++) {
        CoTaskMemFree(files[index]);
    }
    free(files);
}

/// Handles `ProcessFailed` when a WebView2 browser or render process exits unexpectedly.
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

/// Handles `WebResourceRequested`, taking a deferral so the caller can respond asynchronously without blocking the
/// windows thread.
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
        // Forward `Range` header for media byte-range requests.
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

/// Handles `AcceleratorKeyPressed`, routing menu shortcuts, Alt, F10, and mnemonics to the parent window before they
/// reach the page.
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

/// Subscribes to key events inside WebView2 (which otherwise never reach the parent window's message loop).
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

/// Gives `view` the spare controller, now or as soon as it's ready.
///
/// - Returns: `false` if there's none to take.
static bool takeSpare(WLWebView *view);

/// Shared WebView2 browser environment, or `NULL` before initialisation completes.
static ICoreWebView2Environment *environment;
/// Failure `HRESULT` if shared environment creation failed.
static HRESULT environmentResult = S_OK;
/// Whether environment creation is currently in progress.
static bool isEnvironmentStarting;
/// Head of the FIFO queue of webviews awaiting environment creation (each element is retained).
static WLWebView *firstWaiting;

/// Subscribes `body` to `ICoreWebView2`'s `Event` for the lifetime of `view`.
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

/// Subscribes to all `ICoreWebView2` events and installs the resource request filter.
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

/// Disables browser-chrome UI features (status bar, zoom controls, pinch-zoom) inappropriate for desktop apps, and
/// enables the developer tools only if `isInspectable`.
static void applySettings(ICoreWebView2 *core, bool isInspectable) {
    ICoreWebView2Settings *settings = NULL;
    if (!WLCheck(ICoreWebView2_get_Settings(core, &settings), L"ICoreWebView2.Settings")) {
        return;
    }
    ICoreWebView2Settings_put_IsStatusBarEnabled(settings, FALSE);
    ICoreWebView2Settings_put_IsZoomControlEnabled(settings, FALSE);
    ICoreWebView2Settings_put_AreDevToolsEnabled(settings, isInspectable ? TRUE : FALSE);
    ICoreWebView2Settings5 *newer = NULL;
    if (SUCCEEDED(ICoreWebView2Settings_QueryInterface(settings, &IID_ICoreWebView2Settings5, (void **)&newer))) {
        ICoreWebView2Settings5_put_IsPinchZoomEnabled(newer, FALSE);
        ICoreWebView2Settings5_Release(newer);
    }
    ICoreWebView2Settings_Release(settings);
}

/// Sets the WebView2 default background colour to transparent so the parent window shows through.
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

/// Sets the WebView2 default background colour to `color` (`0xRRGGBB`), shown until the page paints and wherever it
/// doesn't.
static void drawBackground(ICoreWebView2Controller *controller, uint32_t color) {
    ICoreWebView2Controller2 *newer = NULL;
    HRESULT result = ICoreWebView2Controller_QueryInterface(
        controller,
        &IID_ICoreWebView2Controller2,
        (void **)&newer
    );
    if (WLCheck(result, L"Asking WebView2 for a background colour")) {
        COREWEBVIEW2_COLOR background = {
            .A = 255,
            .R = (BYTE)((color >> 16) & 0xFF),
            .G = (BYTE)((color >> 8) & 0xFF),
            .B = (BYTE)(color & 0xFF),
        };
        WLCheck(
            ICoreWebView2Controller2_put_DefaultBackgroundColor(newer, background),
            L"ICoreWebView2Controller2.DefaultBackgroundColor"
        );
        ICoreWebView2Controller2_Release(newer);
    }
}

/// Emits ``WLWebViewFailed`` with `result`.
static void fail(WLWebView *view, HRESULT result) {
    emitEvent(view, (WLWebViewEvent){.kind = WLWebViewFailed, .result = result});
}

/// Gives `view` its `controller`, or fails with `status` if there's none; configures it and starts the pending page
/// load.
static void useController(WLWebView *view, HRESULT status, ICoreWebView2Controller *controller) {
    if (isClosed(view)) {
        // The owner window closed while controller creation was pending; close the controller cleanly.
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
    applySettings(core, view->isInspectable);
    listen(view);
    listenToKeys(view);
    if (!view->drawsBackground) {
        stopDrawingBackground(controller);
    }
    else if (view->hasBackgroundColor) {
        drawBackground(controller, view->backgroundColor);
    }
    WLWebViewFill(view);
    WLWindowRaiseFront(view->owner);
    applyVisibility(view);
    loadPage(view);
}

/// Completion callback for `CreateCoreWebView2Controller`.
static void didCreateController(WLHandler *handler, HRESULT status, void *argument) {
    useController(handler->view, status, argument);
}

/// Starts asynchronous `ICoreWebView2Controller` creation using the shared environment, or takes the spare one.
static void createController(WLWebView *view) {
    if (isClosed(view) || takeSpare(view)) {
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

// The spare controller

/// Stages of the controller made by ``WLWebViewPrewarm`` before a webview needs it.
typedef enum {
    /// There's none, or a webview has it already.
    SpareNone,
    /// It's wanted once the shared environment is ready.
    SpareWanted,
    /// WebView2 is making it.
    SpareStarting,
    /// It's ready to be taken.
    SpareReady,
} SpareState;

static SpareState spareState = SpareNone;
/// How many spare controllers were asked for, to tell the current one from one given up while WebView2 was making it.
static uint64_t spareNumber;
/// Hidden window that the spare controller belongs to until a webview takes it. It isn't a message-only window, because
/// WebView2 can't move a controller out of one.
static HWND spareWindow;
/// The spare controller, once it's ready.
static ICoreWebView2Controller *spareController;
/// Webview that takes the spare controller as soon as it's ready (retained), or `NULL`.
static WLWebView *spareTaker;

/// Forgets the spare controller, and destroys its window. A controller still in the window must be closed before.
static void endSpare(void) {
    spareState = SpareNone;
    if (spareController) {
        ICoreWebView2Controller_Release(spareController);
        spareController = NULL;
    }
    if (spareWindow) {
        DestroyWindow(spareWindow);
        spareWindow = NULL;
    }
}

/// Moves the spare controller, which is ready, to `view`'s window.
///
/// - Returns: `false` if WebView2 refused, after closing the controller.
static bool moveSpare(WLWebView *view) {
    ICoreWebView2Controller *controller = spareController;
    ICoreWebView2Controller_AddRef(controller);
    bool isMoved = WLCheck(
        ICoreWebView2Controller_put_ParentWindow(controller, view->window),
        L"ICoreWebView2Controller.ParentWindow"
    );
    if (!isMoved) {
        ICoreWebView2Controller_Close(controller);
    }
    endSpare();
    if (isMoved) {
        useController(view, S_OK, controller);
    }
    ICoreWebView2Controller_Release(controller);
    return isMoved;
}

static bool takeSpare(WLWebView *view) {
    if (spareState == SpareReady) {
        return moveSpare(view);
    }
    if (spareState == SpareStarting && !spareTaker) {
        WLWebViewRetain(view);
        spareTaker = view;
        return true;
    }
    return false;
}

/// Completion callback for the spare controller's `CreateCoreWebView2Controller`.
static void didCreateSpare(WLHandler *handler, HRESULT status, void *argument) {
    ICoreWebView2Controller *controller = argument;
    if (spareState != SpareStarting || handler->page != spareNumber) {
        // It was given up, and its window destroyed.
        if (controller) {
            ICoreWebView2Controller_Close(controller);
        }
        return;
    }
    WLWebView *taker = spareTaker;
    spareTaker = NULL;
    if (!controller || (taker && isClosed(taker))) {
        // A webview that waits for it gets one of its own, or its error.
        if (controller) {
            ICoreWebView2Controller_Close(controller);
        }
        else {
            WLCheck(status, L"Prewarming WebView2");
        }
        endSpare();
    }
    else {
        ICoreWebView2Controller_AddRef(controller);
        spareController = controller;
        spareState = SpareReady;
    }
    if (taker) {
        createController(taker);
        WLWebViewRelease(taker);
    }
}

/// Starts making the spare controller, in a hidden window of its own, using the shared environment.
static void startSpare(void) {
    WLRegisterClass(L"SwiftDuet.Spare", NULL, DefWindowProcW);
    spareWindow = WLMakeWindow(L"SwiftDuet.Spare", L"", WS_POPUP, WS_EX_TOOLWINDOW, NULL);
    if (!spareWindow) {
        spareState = SpareNone;
        return;
    }
    spareState = SpareStarting;
    WLHandler *handler = WLCompletionHandlerCreate(
        &IID_ICoreWebView2CreateCoreWebView2ControllerCompletedHandler,
        didCreateSpare,
        NULL
    );
    spareNumber += 1;
    handler->page = spareNumber;
    HRESULT result = ICoreWebView2Environment_CreateCoreWebView2Controller(
        environment,
        spareWindow,
        (ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *)handler
    );
    if (!WLCheck(result, L"ICoreWebView2Environment.CreateCoreWebView2Controller")) {
        endSpare();
    }
    WLHandlerRelease(handler);
}

void WLWebViewEndSpare(void) {
    if (spareController) {
        WLCheck(ICoreWebView2Controller_Close(spareController), L"ICoreWebView2Controller.Close");
    }
    if (!spareTaker) {
        endSpare();
    }
}

/// Completes shared environment startup and flushes all queued webviews.
static void finishEnvironment(HRESULT result, ICoreWebView2Environment *created) {
    isEnvironmentStarting = false;
    environmentResult = result;
    if (created) {
        ICoreWebView2Environment_AddRef(created);
        environment = created;
    }
    WLWebView *view = firstWaiting;
    firstWaiting = NULL;
    if (spareState == SpareWanted) {
        spareState = SpareNone;
        // A webview that already waits is as soon ready with a controller of its own.
        if (environment && !view) {
            startSpare();
        }
    }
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

/// Completion callback for `CreateCoreWebView2EnvironmentWithOptions`.
static void didCreateEnvironment(WLHandler *handler, HRESULT status, void *argument) {
    (void)handler;
    finishEnvironment(FAILED(status) || argument ? status : E_FAIL, argument);
}

/// Initiates creation of the shared WebView2 environment if not already in progress.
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

/// Starts the shared environment and then the spare controller, unless a webview or another call did it before.
static void prewarm(void *payload) {
    wchar_t *dataFolder = payload;
    if (!environment && !isEnvironmentStarting && SUCCEEDED(environmentResult)) {
        spareState = SpareWanted;
        startEnvironment(dataFolder);
    }
    else if (environment && spareState == SpareNone) {
        startSpare();
    }
    free(dataFolder);
}

void WLWebViewPrewarm(const uint16_t *dataFolder) {
    WLPost(prewarm, WLCopy(dataFolder));
}

/// Closes the spare controller on the windows thread.
static void releaseSpare(void *payload) {
    (void)payload;
    WLWebViewEndSpare();
}

void WLWebViewReleaseSpare(void) {
    WLPost(releaseSpare, NULL);
}

/// Synchronous creation request executed on the windows thread.
typedef struct {
    WLWindow *window;
    const WLWebViewOptions *options;
    const WLWebViewHandlers *handlers;
    void *context;
    WLWebView *view;
} Creation;

/// Creates `WLWebView` state on the windows thread and begins controller (or shared environment) creation.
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
    view->hasBackgroundColor = creation->options->hasBackgroundColor;
    view->backgroundColor = creation->options->backgroundColor;
    view->isInspectable = creation->options->isInspectable;
    // Start visible so initial page loading is not throttled while the parent window is still hidden.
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
        // Older WebView2 runtimes fall back to printing with the default printer and its settings.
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

// Window geometry and visibility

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
    applyVisibility(view);
}

void WLWebViewTakeFocus(WLWebView *view) {
    if (view->controller) {
        ICoreWebView2Controller_MoveFocus(view->controller, COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
    }
}

// Intercepted resource requests

/// Asynchronous response payload posted to the windows thread.
typedef struct {
    WLResourceRequest *request;
    int32_t status;
    wchar_t *reason;
    wchar_t *headers;
    IStream *body;
    bool isAbandoned;
} Answer;

/// Completes the deferred WebView2 resource request on the windows thread.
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
    // Copy the response body immediately before returning to the caller.
    answer->body = SHCreateMemStream(body, (UINT)count);
    WLPost(answerRequest, answer);
}

void WLResourceRequestAbandon(WLResourceRequest *request) {
    Answer *answer = WLNew(Answer);
    answer->request = request;
    answer->isAbandoned = true;
    WLPost(answerRequest, answer);
}
