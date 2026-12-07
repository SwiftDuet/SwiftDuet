// The COM objects to which WebView2 reports its events, and the ends of what it does asynchronously.

#ifndef WINDOWSLAYER_HANDLER_H
#define WINDOWSLAYER_HANDLER_H

#include "Internal.h"

/// A COM object with a single method, `Invoke`. It can be passed to WebView2 as a handler of its interface.
typedef struct WLHandler WLHandler;

/// What a handler runs: with an event's arguments, or with the status and the result of a call.
typedef void (*WLHandlerBody)(WLHandler *handler, HRESULT status, void *argument);

struct WLHandler {
    /// The table of the object's functions, which COM expects first.
    const void *functions;
    /// The number of references.
    volatile LONG references;
    /// The identifier of its interface.
    const IID *identifier;
    /// What it runs.
    WLHandlerBody body;
    /// What it belongs to, which it holds.
    WLWebView *view;
    /// Whether it ran.
    bool isDone;
    /// Runs when it's no longer needed, whether it ran or not. `NULL` for nothing.
    void (*end)(WLHandler *handler);
    /// What its body needs.
    uint64_t page;
    WLScriptCompletion completion;
    WLPrintCompletion printCompletion;
    void *context;
};

/// Creates the handler of an event, with a reference that must be released.
WLHandler *WLEventHandlerCreate(const IID *identifier, WLHandlerBody body, WLWebView *view);

/// Creates the handler of the end of a call, with a reference that must be released.
WLHandler *WLCompletionHandlerCreate(const IID *identifier, WLHandlerBody body, WLWebView *view);

/// Creates the handler of the end of a call whose result is a number, such as an enumeration or a `BOOL`, which its body
/// receives as a pointer to an `int32_t`. It has a reference that must be released.
WLHandler *WLNumberCompletionHandlerCreate(const IID *identifier, WLHandlerBody body, WLWebView *view);

/// Releases a reference to a handler.
void WLHandlerRelease(WLHandler *handler);

/// Adds a reference to a webview.
void WLWebViewRetain(WLWebView *view);

/// Removes a reference from a webview.
void WLWebViewRelease(WLWebView *view);

#endif
