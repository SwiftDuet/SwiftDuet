#include "Handler.h"
#include <stdlib.h>

/// COM vtable layout for WebView2 event handlers (two pointer parameters).
typedef struct {
    HRESULT(STDMETHODCALLTYPE *query)(WLHandler *handler, REFIID identifier, void **answer);
    ULONG(STDMETHODCALLTYPE *addReference)(WLHandler *handler);
    ULONG(STDMETHODCALLTYPE *release)(WLHandler *handler);
    HRESULT(STDMETHODCALLTYPE *invoke)(WLHandler *handler, void *sender, void *arguments);
} EventFunctions;

/// COM vtable layout for WebView2 async completion handlers (status + pointer result).
typedef struct {
    HRESULT(STDMETHODCALLTYPE *query)(WLHandler *handler, REFIID identifier, void **answer);
    ULONG(STDMETHODCALLTYPE *addReference)(WLHandler *handler);
    ULONG(STDMETHODCALLTYPE *release)(WLHandler *handler);
    HRESULT(STDMETHODCALLTYPE *invoke)(WLHandler *handler, HRESULT status, void *result);
} CompletionFunctions;

/// COM vtable layout for WebView2 async completion handlers returning a 32-bit scalar (enum or `BOOL`).
typedef struct {
    HRESULT(STDMETHODCALLTYPE *query)(WLHandler *handler, REFIID identifier, void **answer);
    ULONG(STDMETHODCALLTYPE *addReference)(WLHandler *handler);
    ULONG(STDMETHODCALLTYPE *release)(WLHandler *handler);
    HRESULT(STDMETHODCALLTYPE *invoke)(WLHandler *handler, HRESULT status, int32_t result);
} NumberCompletionFunctions;

/// `IUnknown::QueryInterface` supporting `IUnknown` and the handler's own interface.
static HRESULT STDMETHODCALLTYPE query(WLHandler *handler, REFIID identifier, void **answer) {
    if (!answer) {
        return E_POINTER;
    }
    if (!IsEqualIID(identifier, &IID_IUnknown) && !IsEqualIID(identifier, handler->identifier)) {
        *answer = NULL;
        return E_NOINTERFACE;
    }
    InterlockedIncrement(&handler->references);
    *answer = handler;
    return S_OK;
}

/// `AddRef`.
static ULONG STDMETHODCALLTYPE addReference(WLHandler *handler) {
    return (ULONG)InterlockedIncrement(&handler->references);
}

/// `Release`.
static ULONG STDMETHODCALLTYPE release(WLHandler *handler) {
    LONG references = InterlockedDecrement(&handler->references);
    if (references == 0) {
        if (handler->end) {
            handler->end(handler);
        }
        if (handler->view) {
            WLWebViewRelease(handler->view);
        }
        free(handler);
    }
    return (ULONG)references;
}

/// `Invoke` implementation for event handlers.
static HRESULT STDMETHODCALLTYPE invokeEvent(WLHandler *handler, void *sender, void *arguments) {
    (void)sender;
    if (!arguments) {
        return E_POINTER;
    }
    handler->isDone = true;
    handler->body(handler, S_OK, arguments);
    return S_OK;
}

/// `Invoke` implementation for pointer-result completion handlers.
static HRESULT STDMETHODCALLTYPE invokeCompletion(WLHandler *handler, HRESULT status, void *result) {
    handler->isDone = true;
    handler->body(handler, status, result);
    return S_OK;
}

/// `Invoke` implementation for 32-bit scalar completion handlers.
static HRESULT STDMETHODCALLTYPE invokeNumberCompletion(WLHandler *handler, HRESULT status, int32_t result) {
    handler->isDone = true;
    handler->body(handler, status, &result);
    return S_OK;
}

static const EventFunctions eventFunctions = {query, addReference, release, invokeEvent};
static const CompletionFunctions completionFunctions = {query, addReference, release, invokeCompletion};
static const NumberCompletionFunctions numberCompletionFunctions = {
    query,
    addReference,
    release,
    invokeNumberCompletion,
};

/// Creates a handler.
static WLHandler *create(const void *functions, const IID *identifier, WLHandlerBody body, WLWebView *view) {
    WLHandler *handler = WLNew(WLHandler);
    handler->functions = functions;
    handler->references = 1;
    handler->identifier = identifier;
    handler->body = body;
    handler->view = view;
    if (view) {
        WLWebViewRetain(view);
    }
    return handler;
}

WLHandler *WLEventHandlerCreate(const IID *identifier, WLHandlerBody body, WLWebView *view) {
    return create(&eventFunctions, identifier, body, view);
}

WLHandler *WLCompletionHandlerCreate(const IID *identifier, WLHandlerBody body, WLWebView *view) {
    return create(&completionFunctions, identifier, body, view);
}

WLHandler *WLNumberCompletionHandlerCreate(const IID *identifier, WLHandlerBody body, WLWebView *view) {
    return create(&numberCompletionFunctions, identifier, body, view);
}

void WLHandlerRelease(WLHandler *handler) {
    release(handler);
}
