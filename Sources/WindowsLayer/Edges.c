// The edges by which the user resizes a window without a frame.
//
// The webview fills such a window, and its windows, which belong to another process, take the mouse. So the edges are a
// window of their own in front of them, and of the overlays, which draws nothing, has a hole where the page is, and
// passes what the user does to the window, as if the edges were its own.

#include "Internal.h"
#include <windowsx.h>

/// The width of the edges, in points.
#define EDGE_WIDTH 5

/// The width of the edges of a window, in pixels.
static int widthIn(HWND window) {
    return (int)GetDpiForWindow(window) * EDGE_WIDTH / USER_DEFAULT_SCREEN_DPI;
}

/// The part of the frame that a point of a window is on, as `WM_NCHITTEST` answers it, given the width of the edges,
/// all in pixels. The corners are twice as long as the edges are wide.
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

/// Handles the messages of the edges' windows.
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
        // The window resizes as if the user had pressed its own edge.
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
    // Without `WS_EX_TRANSPARENT`, the system cuts the edges out of the webview behind them, and what is behind the
    // window shows.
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
    if (IsZoomed(parent)) {
        ShowWindow(edges, SW_HIDE);
        return;
    }
    RECT content = {0};
    GetClientRect(parent, &content);
    int width = widthIn(parent);
    // The system takes over the region.
    HRGN region = CreateRectRgn(0, 0, content.right, content.bottom);
    HRGN hole = CreateRectRgn(width, width, content.right - width, content.bottom - width);
    CombineRgn(region, region, hole, RGN_DIFF);
    DeleteObject(hole);
    SetWindowRgn(edges, region, FALSE);
    SetWindowPos(edges, HWND_TOP, 0, 0, content.right, content.bottom, SWP_NOACTIVATE | SWP_SHOWWINDOW);
}
