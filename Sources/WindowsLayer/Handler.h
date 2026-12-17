// COM callback wrappers used to receive WebView2 events and asynchronous operation completions.

#ifndef WINDOWSLAYER_HANDLER_H
#define WINDOWSLAYER_HANDLER_H

#include "Internal.h"

/// Single-method (`Invoke`) COM callback wrapper compatible with WebView2 handler interfaces.
typedef struct WLHandler WLHandler;

/// Handler callback invoked with event arguments (`status == S_OK`) or an async completion status and result.
typedef void (*WLHandlerBody)(WLHandler *handler, HRESULT status, void *argument);

struct WLHandler {
    /// COM vtable pointer (must be the first member).
    const void *functions;
    /// COM reference count.
    volatile LONG references;
    /// IID of the WebView2 handler interface implemented by this instance.
    const IID *identifier;
    /// Callback function invoked when WebView2 calls `Invoke`.
    WLHandlerBody body;
    /// Associated webview, retained for the handler's lifetime.
    WLWebView *view;
    /// Whether `Invoke` has been called.
    bool isDone;
    /// Optional cleanup hook called on final release regardless of whether `Invoke` ran, or `NULL`.
    void (*end)(WLHandler *handler);
    /// Handler-specific payload fields.
    uint64_t page;
    WLScriptCompletion completion;
    WLPrintCompletion printCompletion;
    void *context;
};

/// Creates an event handler for `identifier` with an initial reference count of 1 (caller must release).
WLHandler *WLEventHandlerCreate(const IID *identifier, WLHandlerBody body, WLWebView *view);

/// Creates an async completion handler taking a pointer/object result (caller must release).
WLHandler *WLCompletionHandlerCreate(const IID *identifier, WLHandlerBody body, WLWebView *view);

/// Creates an async completion handler taking a 32-bit scalar result (such as an enum or `BOOL`), passed to `body` as
/// a pointer to `int32_t` (caller must release).
WLHandler *WLNumberCompletionHandlerCreate(const IID *identifier, WLHandlerBody body, WLWebView *view);

/// Releases one reference to `handler`.
void WLHandlerRelease(WLHandler *handler);

/// Increments the reference count of `view`.
void WLWebViewRetain(WLWebView *view);

/// Decrements the reference count of `view`.
void WLWebViewRelease(WLWebView *view);

#endif
