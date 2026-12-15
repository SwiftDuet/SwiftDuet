// The overlays: windows in front of a window's webview, which the layer's user fills with the system's own controls,
// or with what another library draws in a window.
//
// An overlay's window, its host, belongs to the windows' thread, as its parent does: a child whose parent is another
// thread's makes the two threads wait for each other. Where the overlay isn't shown, the hub is the host's parent, so
// that what is in it goes on existing, and can be shown again, in the same window or in another.

#include "Internal.h"
#include <math.h>
#include <stdlib.h>

struct WLOverlay {
    /// The host, or `NULL` until the overlay is first shown, and once the thread has ended.
    HWND handle;
    /// Fill the host and handle its messages.
    WLOverlayHandlers handlers;
    /// Goes with the handlers.
    void *context;
    /// The host's rectangle in the content area, in points.
    WLRect frame;
    bool isHidden;
    /// The window that shows it, or `NULL`.
    WLWindow *window;
    /// The overlay in front of this one in the same window, or `NULL`.
    struct WLOverlay *above;
    /// The next of the overlays that have a host.
    struct WLOverlay *next;
};

/// The first of the overlays that have a host.
static WLOverlay *overlays;

// The host

/// Handles the messages of the hosts.
static LRESULT CALLBACK overlayProcedure(HWND handle, UINT message, WPARAM wParam, LPARAM lParam) {
    WLOverlay *overlay = (WLOverlay *)GetWindowLongPtrW(handle, GWLP_USERDATA);
    intptr_t answer = 0;
    if (overlay && overlay->handlers.message
        && overlay->handlers.message(overlay->context, handle, message, wParam, lParam, &answer)) {
        return answer;
    }
    return DefWindowProcW(handle, message, wParam, lParam);
}

/// Creates an overlay's host in a window, hidden and empty.
///
/// - Returns: Whether it could. If not, a warning is reported.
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

/// Destroys an overlay's host, with the windows in it.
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

/// Gives an overlay's host its rectangle, in the pixels of the window's screen. The sides are rounded, rather than the
/// size, so that overlays side by side in the page have no gap between them.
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

/// Whether a window is an overlay's host, or is in it.
static bool contains(const WLOverlay *overlay, HWND window) {
    return window && (window == overlay->handle || IsChild(overlay->handle, window));
}

/// Hides an overlay's host. If the keyboard's focus was in it, the window has it, and gives it to the page.
static void hideHost(const WLOverlay *overlay) {
    bool hadFocus = contains(overlay, GetFocus());
    ShowWindow(overlay->handle, SW_HIDE);
    if (hadFocus) {
        SetFocus(overlay->window->handle);
    }
}

/// Takes an overlay out of the order of its window's, without changing its host.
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

/// Takes an overlay away from its window, and keeps its host in the hub.
static void park(WLOverlay *overlay) {
    hideHost(overlay);
    unlink(overlay);
    SetParent(overlay->handle, WLHub());
}

// The overlays of a window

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

// What is asked of an overlay

WLOverlay *WLOverlayCreate(const WLOverlayHandlers *handlers, void *context) {
    WLOverlay *overlay = WLNew(WLOverlay);
    overlay->handlers = *handlers;
    overlay->context = context;
    return overlay;
}

/// Destroys an overlay's host, if it has one, and frees the overlay.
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
        // The windows' thread doesn't know it, and may not be running.
        destroy(overlay);
    }
}

void *WLOverlayGetHandle(const WLOverlay *overlay) {
    return overlay->handle;
}

/// What the functions that show and change an overlay pass to the thread.
typedef struct {
    WLOverlay *overlay;
    WLWindow *window;
    WLRect frame;
    bool isHidden;
} Change;

/// Shows an overlay in front of a window's webview and of its other overlays.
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
        // Before it has its size, so that the WM_SIZE that gives it finds what fills the host.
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

/// Takes an overlay away from its window.
static void removeFromWindow(void *payload) {
    WLOverlay *overlay = payload;
    if (overlay->window) {
        park(overlay);
    }
}

void WLOverlayRemove(WLOverlay *overlay) {
    WLRun(removeFromWindow, overlay);
}

/// Sets the rectangle of an overlay.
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

/// Hides an overlay, or shows it again.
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
