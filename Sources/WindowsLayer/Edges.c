// Invisible resize-border child window for frameless windows.
//
// Because WebView2 renders in out-of-process child HWNDs that intercept pointer input across the entire client area, a
// hollow child window sits in front of the webview and overlays, leaving the interior open and forwarding border drags
// and double-clicks to the parent window as non-client hit-test actions.

#include "Internal.h"
#include <windowsx.h>

/// Resize border thickness in points.
#define EDGE_WIDTH 5

/// Returns the resize border thickness for `window` in physical pixels.
static int widthIn(HWND window) {
    return (int)GetDpiForWindow(window) * EDGE_WIDTH / USER_DEFAULT_SCREEN_DPI;
}

/// Maps a screen-space `point` to a `WM_NCHITTEST` border/corner hit-test code for `frame` given `width` in pixels.
/// Corner hit zones extend twice the edge width along each axis.
static LRESULT partAt(POINT point, RECT frame, int width) {
    LONG left = point.x - frame.left;
    LONG right = frame.right - 1 - point.x;
    LONG top = point.y - frame.top;
    LONG bottom = frame.bottom - 1 - point.y;
    if (min(min(left, right), min(top, bottom)) >= width) {
        return HTCLIENT;
    }
    LONG corner = width * 2;
    if (top < corner) {
        if (left < corner) {
            return HTTOPLEFT;
        }
        if (right < corner) {
            return HTTOPRIGHT;
        }
    }
    if (bottom < corner) {
        if (left < corner) {
            return HTBOTTOMLEFT;
        }
        if (right < corner) {
            return HTBOTTOMRIGHT;
        }
    }
    if (left < width) {
        return HTLEFT;
    }
    if (right < width) {
        return HTRIGHT;
    }
    return top < width ? HTTOP : HTBOTTOM;
}

/// Window procedure for the resize-border overlay window.
static LRESULT CALLBACK edgesProcedure(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    switch (message) {
    case WM_NCHITTEST: {
        RECT frame = {0};
        GetWindowRect(window, &frame);
        POINT point = {.x = GET_X_LPARAM(lParam), .y = GET_Y_LPARAM(lParam)};
        return partAt(point, frame, widthIn(window));
    }
    case WM_NCLBUTTONDOWN:
    case WM_NCLBUTTONDBLCLK:
        // Forward non-client clicks to the parent window so dragging/double-clicking resizes the parent.
        ReleaseCapture();
        PostMessageW(GetParent(window), message, wParam, lParam);
        return 0;
    case WM_ERASEBKGND:
        return 1;
    default:
        return DefWindowProcW(window, message, wParam, lParam);
    }
}

HWND WLEdgesCreate(HWND parent) {
    WLRegisterClass(L"SwiftDuet.ResizeBorder", NULL, edgesProcedure);
    // `WS_EX_TRANSPARENT` prevents Windows from clipping this child window out of the webview underneath.
    return WLMakeWindow(
        L"SwiftDuet.ResizeBorder",
        L"",
        WS_CHILD | WS_CLIPSIBLINGS,
        WS_EX_TRANSPARENT,
        parent
    );
}

void WLEdgesUpdate(HWND edges) {
    HWND parent = GetParent(edges);
    // A window in full screen has no resizable frame.
    if (IsZoomed(parent) || !(GetWindowLongPtrW(parent, GWL_STYLE) & WS_THICKFRAME)) {
        ShowWindow(edges, SW_HIDE);
        return;
    }
    RECT content = {0};
    GetClientRect(parent, &content);
    int width = widthIn(parent);
    // `SetWindowRgn` takes ownership of `region`.
    HRGN region = CreateRectRgn(0, 0, content.right, content.bottom);
    HRGN hole = CreateRectRgn(width, width, content.right - width, content.bottom - width);
    CombineRgn(region, region, hole, RGN_DIFF);
    DeleteObject(hole);
    SetWindowRgn(edges, region, FALSE);
    SetWindowPos(edges, HWND_TOP, 0, 0, content.right, content.bottom, SWP_NOACTIVATE | SWP_SHOWWINDOW);
}
