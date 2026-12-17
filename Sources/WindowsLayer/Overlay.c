// Native overlay host windows layered in front of a window's webview.
//
// Each overlay host `HWND` lives on the windows thread alongside its parent window (cross-thread parent/child windows
// would implicitly synchronise message queues and risk deadlocks). When detached from a window, the host is reparented
// to the hidden hub window so its child controls stay alive and can be reattached later.

#include "Internal.h"
#include <math.h>
#include <stdlib.h>

struct WLOverlay {
    /// Native host `HWND`, or `NULL` before first attachment or after thread shutdown.
    HWND handle;
    /// Caller lifecycle and message callbacks.
    WLOverlayHandlers handlers;
    /// Caller context passed to `handlers`.
    void *context;
    /// Frame in points relative to the parent window's content area.
    WLRect frame;
    bool isHidden;
    /// Currently attached window, or `NULL` if detached.
    WLWindow *window;
    /// Next overlay above this one in the same window's z-order, or `NULL`.
    struct WLOverlay *above;
    /// Next overlay in the global list of overlays with a live host `HWND`.
    struct WLOverlay *next;
};

/// Head of the global linked list of overlays with a live host `HWND`.
static WLOverlay *overlays;

// Host window management

/// Window procedure for overlay host windows; delegates first to the caller's optional message hook.
static LRESULT CALLBACK overlayProcedure(HWND handle, UINT message, WPARAM wParam, LPARAM lParam) {
    WLOverlay *overlay = (WLOverlay *)GetWindowLongPtrW(handle, GWLP_USERDATA);
    intptr_t answer = 0;
    if (overlay && overlay->handlers.message
        && overlay->handlers.message(overlay->context, handle, message, wParam, lParam, &answer)) {
        return answer;
    }
    return DefWindowProcW(handle, message, wParam, lParam);
}

/// Creates the hidden host `HWND` as a child of `window` (reporting a warning on failure).
static bool makeHost(WLOverlay *overlay, const WLWindow *window) {
    WLRegisterClass(L"SwiftDuet.Overlay", (HBRUSH)(COLOR_WINDOW + 1), overlayProcedure);
    HWND handle = WLMakeWindow(
        L"SwiftDuet.Overlay",
        L"",
        WS_CHILD | WS_CLIPCHILDREN | WS_CLIPSIBLINGS,
        0,
        window->handle
    );
    if (!handle) {
        WLCheck(WLLastResult(), L"Creating the window of an overlay");
        return false;
    }
    SetWindowLongPtrW(handle, GWLP_USERDATA, (LONG_PTR)overlay);
    overlay->handle = handle;
    overlay->next = overlays;
    overlays = overlay;
    return true;
}

/// Destroys the overlay's host `HWND` (and its child controls) and unlinks it from the global list.
static void destroyHost(WLOverlay *overlay) {
    for (WLOverlay **link = &overlays; *link; link = &(*link)->next) {
        if (*link == overlay) {
            *link = overlay->next;
            break;
        }
    }
    DestroyWindow(overlay->handle);
    overlay->handle = NULL;
}

/// Positions and sizes the overlay host in pixels for the parent window's DPI. Rounding edges rather than width/height
/// prevents 1-pixel gaps between adjacent overlays.
static void place(const WLOverlay *overlay) {
    double scale = (double)GetDpiForWindow(overlay->window->handle) / USER_DEFAULT_SCREEN_DPI;
    WLRect frame = overlay->frame;
    int left = (int)lround(frame.origin.x * scale);
    int top = (int)lround(frame.origin.y * scale);
    int right = (int)lround((frame.origin.x + frame.size.width) * scale);
    int bottom = (int)lround((frame.origin.y + frame.size.height) * scale);
    SetWindowPos(
        overlay->handle,
        NULL,
        left,
        top,
        max(right - left, 0),
        max(bottom - top, 0),
        SWP_NOZORDER | SWP_NOACTIVATE
    );
}

/// Returns `true` if `window` is `overlay`'s host or a descendant of it.
static bool contains(const WLOverlay *overlay, HWND window) {
    return window && (window == overlay->handle || IsChild(overlay->handle, window));
}

/// Hides the overlay host, returning focus to the parent window (which forwards it to the webview) if a child control
/// inside the overlay was focused.
static void hideHost(const WLOverlay *overlay) {
    bool hadFocus = contains(overlay, GetFocus());
    ShowWindow(overlay->handle, SW_HIDE);
    if (hadFocus) {
        SetFocus(overlay->window->handle);
    }
}

/// Removes `overlay` from its parent window's linked list without modifying its `HWND`.
static void unlink(WLOverlay *overlay) {
    for (WLOverlay **link = &overlay->window->overlays; *link; link = &(*link)->above) {
        if (*link == overlay) {
            *link = overlay->above;
            break;
        }
    }
    overlay->above = NULL;
    overlay->window = NULL;
}

/// Detaches `overlay` from its window and reparents its host `HWND` to the hidden hub window so its contents survive.
static void park(WLOverlay *overlay) {
    hideHost(overlay);
    unlink(overlay);
    SetParent(overlay->handle, WLHub());
}

// Per-window overlay operations

void WLWindowRaiseOverlays(const WLWindow *window) {
    for (const WLOverlay *overlay = window->overlays; overlay; overlay = overlay->above) {
        SetWindowPos(overlay->handle, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    }
}

void WLWindowPlaceOverlays(const WLWindow *window) {
    for (const WLOverlay *overlay = window->overlays; overlay; overlay = overlay->above) {
        place(overlay);
    }
}

bool WLWindowHasInOverlay(const WLWindow *window, HWND handle) {
    for (const WLOverlay *overlay = window->overlays; overlay; overlay = overlay->above) {
        if (contains(overlay, handle)) {
            return true;
        }
    }
    return false;
}

void WLWindowParkOverlays(WLWindow *window) {
    while (window->overlays) {
        park(window->overlays);
    }
}

void WLOverlayEndAll(void) {
    while (overlays) {
        destroyHost(overlays);
    }
}

// Public overlay operations

WLOverlay *WLOverlayCreate(const WLOverlayHandlers *handlers, void *context) {
    WLOverlay *overlay = WLNew(WLOverlay);
    overlay->handlers = *handlers;
    overlay->context = context;
    return overlay;
}

/// Detaches and destroys `overlay`'s host `HWND` (if created), releases the context, and frees `overlay`.
static void destroy(void *payload) {
    WLOverlay *overlay = payload;
    if (overlay->window) {
        hideHost(overlay);
        unlink(overlay);
    }
    if (overlay->handle) {
        destroyHost(overlay);
    }
    overlay->handlers.release(overlay->context);
    free(overlay);
}

void WLOverlayDestroy(WLOverlay *overlay) {
    if (overlay->handle) {
        WLPost(destroy, overlay);
    }
    else {
        // No host was ever created, so the windows thread has no references to it and may not even be running.
        destroy(overlay);
    }
}

void *WLOverlayGetHandle(const WLOverlay *overlay) {
    return overlay->handle;
}

/// Parameters for attaching or updating an overlay on the windows thread.
typedef struct {
    WLOverlay *overlay;
    WLWindow *window;
    WLRect frame;
    bool isHidden;
} Change;

/// Attaches `overlay` on top of `window`'s webview and existing overlays.
static void show(void *payload) {
    const Change *change = payload;
    WLOverlay *overlay = change->overlay;
    WLWindow *window = change->window;
    bool isNew = !overlay->handle;
    if (isNew && !makeHost(overlay, window)) {
        return;
    }
    bool isElsewhere = !isNew && overlay->window != window;
    if (isElsewhere && overlay->window) {
        hideHost(overlay);
    }
    if (overlay->window) {
        unlink(overlay);
    }
    if (isElsewhere) {
        SetParent(overlay->handle, window->handle);
    }
    WLOverlay **link = &window->overlays;
    while (*link) {
        link = &(*link)->above;
    }
    *link = overlay;
    overlay->window = window;
    overlay->frame = change->frame;
    overlay->isHidden = change->isHidden;
    if (isNew) {
        // Populate the host before `place` triggers `WM_SIZE` so child controls are already present.
        overlay->handlers.fill(overlay->context, overlay->handle);
    }
    place(overlay);
    if (!overlay->isHidden) {
        ShowWindow(overlay->handle, SW_SHOWNA);
    }
    WLWindowRaiseFront(window);
}

void WLWindowAddOverlay(WLWindow *window, WLOverlay *overlay, WLRect frame, bool isHidden) {
    Change change = {.overlay = overlay, .window = window, .frame = frame, .isHidden = isHidden};
    WLRun(show, &change);
}

/// Detaches `overlay` from its current window.
static void removeFromWindow(void *payload) {
    WLOverlay *overlay = payload;
    if (overlay->window) {
        park(overlay);
    }
}

void WLOverlayRemove(WLOverlay *overlay) {
    WLRun(removeFromWindow, overlay);
}

/// Updates an overlay's frame.
static void setFrame(void *payload) {
    Change change = *(Change *)payload;
    free(payload);
    change.overlay->frame = change.frame;
    if (change.overlay->window) {
        place(change.overlay);
    }
}

void WLOverlaySetFrame(WLOverlay *overlay, WLRect frame) {
    Change *change = WLNew(Change);
    *change = (Change){.overlay = overlay, .frame = frame};
    WLPost(setFrame, change);
}

/// Shows or hides an overlay.
static void setHidden(void *payload) {
    Change change = *(Change *)payload;
    free(payload);
    change.overlay->isHidden = change.isHidden;
    if (!change.overlay->window) {
        return;
    }
    if (change.isHidden) {
        hideHost(change.overlay);
    }
    else {
        ShowWindow(change.overlay->handle, SW_SHOWNA);
    }
}

void WLOverlaySetHidden(WLOverlay *overlay, bool isHidden) {
    Change *change = WLNew(Change);
    *change = (Change){.overlay = overlay, .isHidden = isHidden};
    WLPost(setHidden, change);
}
