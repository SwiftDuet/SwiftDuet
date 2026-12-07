#include "Handler.h"
#include <stdlib.h>

/// The functions of a handler of an event. The handlers of every event have the same, whose arguments are pointers.
typedef struct {
    HRESULT(STDMETHODCALLTYPE *query)(WLHandler *handler, REFIID identifier, void **answer);
    ULONG(STDMETHODCALLTYPE *addReference)(WLHandler *handler);
    ULONG(STDMETHODCALLTYPE *release)(WLHandler *handler);
    HRESULT(STDMETHODCALLTYPE *invoke)(WLHandler *handler, void *sender, void *arguments);
} EventFunctions;

/// The functions of a handler of the end of a call. Every one has the same: they get a status and a pointer.
typedef struct {
    HRESULT(STDMETHODCALLTYPE *query)(WLHandler *handler, REFIID identifier, void **answer);
    ULONG(STDMETHODCALLTYPE *addReference)(WLHandler *handler);
    ULONG(STDMETHODCALLTYPE *release)(WLHandler *handler);
    HRESULT(STDMETHODCALLTYPE *invoke)(WLHandler *handler, HRESULT status, void *result);
} CompletionFunctions;

/// The functions of a handler of the end of a call whose result is a number of 32 bits, such as an enumeration or a
/// `BOOL`.
typedef struct {
    HRESULT(STDMETHODCALLTYPE *query)(WLHandler *handler, REFIID identifier, void **answer);
    ULONG(STDMETHODCALLTYPE *addReference)(WLHandler *handler);
    ULONG(STDMETHODCALLTYPE *release)(WLHandler *handler);
    HRESULT(STDMETHODCALLTYPE *invoke)(WLHandler *handler, HRESULT status, int32_t result);
} NumberCompletionFunctions;

/// `QueryInterface`: the object has only its own interface, and the one that every object has.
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

/// `Invoke`, of the handler of an event.
static HRESULT STDMETHODCALLTYPE invokeEvent(WLHandler *handler, void *sender, void *arguments) {
    (void)sender;
    if (!arguments) {
        return E_POINTER;
    }
    handler->isDone = true;
    handler->body(handler, S_OK, arguments);
    return S_OK;
}

/// `Invoke`, of the handler of the end of a call.
static HRESULT STDMETHODCALLTYPE invokeCompletion(WLHandler *handler, HRESULT status, void *result) {
    handler->isDone = true;
    handler->body(handler, status, result);
    return S_OK;
}

/// `Invoke`, of the handler of the end of a call whose result is a number.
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
