// Native Win32 windows, geometry, icons, attention requests, and dynamic active-window ownership.

#include "Image.h"
#include <dwmapi.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

WLWindow *WLWindows;

/// Monotonic counter incremented each time an eligible (non-tool) window is activated, used to order dynamic owners.
static uint64_t activations;

// Geometry helpers

/// Returns the DPI scale factor (pixels per point) for `handle`'s monitor.
static double scaleOf(HWND handle) {
    return GetDpiForWindow(handle) / (double)USER_DEFAULT_SCREEN_DPI;
}

/// Converts `points` to rounded physical pixels using `window`'s monitor DPI.
static LONG pixels(const WLWindow *window, double points) {
    return lround(points * scaleOf(window->handle));
}

/// Returns the width of `rectangle`.
static LONG widthOf(const RECT *rectangle) {
    return rectangle->right - rectangle->left;
}

/// Returns the height of `rectangle`.
static LONG heightOf(const RECT *rectangle) {
    return rectangle->bottom - rectangle->top;
}

/// Converts `rectangle` from physical pixels to points using `scale`.
static WLRect inPoints(const RECT *rectangle, double scale) {
    return (WLRect){
        .origin = {.x = rectangle->left / scale, .y = rectangle->top / scale},
        .size = {.width = widthOf(rectangle) / scale, .height = heightOf(rectangle) / scale},
    };
}

/// Returns `MONITORINFO` for `window`'s monitor (or the nearest monitor).
static MONITORINFO screenOf(const WLWindow *window) {
    MONITORINFO screen = {.cbSize = sizeof(MONITORINFO)};
    GetMonitorInfoW(MonitorFromWindow(window->handle, MONITOR_DEFAULTTONEAREST), &screen);
    return screen;
}

/// Returns the outer window frame in pixels, or the restored frame if `window` is currently minimised.
static RECT frameOf(const WLWindow *window) {
    RECT frame = {0};
    if (!IsIconic(window->handle)) {
        GetWindowRect(window->handle, &frame);
        return frame;
    }
    WINDOWPLACEMENT placement = {.length = sizeof(WINDOWPLACEMENT)};
    GetWindowPlacement(window->handle, &placement);
    // `rcNormalPosition` is in workspace coordinates; offset by the work-area origin to convert to screen coordinates.
    frame = placement.rcNormalPosition;
    MONITORINFO screen = screenOf(window);
    OffsetRect(&frame, screen.rcWork.left - screen.rcMonitor.left, screen.rcWork.top - screen.rcMonitor.top);
    return frame;
}

/// Returns the non-client border insets in pixels (`left` and `top` are negative).
static RECT bordersOf(const WLWindow *window) {
    RECT borders = {0};
    if (window->hasFrame && !window->isFullScreen) {
        // Include the menu bar in the non-client insets (assuming a single-row menu bar).
        AdjustWindowRectExForDpi(
            &borders,
            (DWORD)GetWindowLongPtrW(window->handle, GWL_STYLE),
            window->menu != NULL,
            (DWORD)GetWindowLongPtrW(window->handle, GWL_EXSTYLE),
            GetDpiForWindow(window->handle)
        );
    }
    return borders;
}

/// Returns the content area size in points, or the restored content size if `window` is currently minimised.
static WLSize contentSizeOf(const WLWindow *window) {
    double scale = scaleOf(window->handle);
    if (!IsIconic(window->handle)) {
        RECT content = {0};
        GetClientRect(window->handle, &content);
        return inPoints(&content, scale).size;
    }
    RECT frame = frameOf(window);
    RECT borders = bordersOf(window);
    return (WLSize){
        .width = (widthOf(&frame) - widthOf(&borders)) / scale,
        .height = (heightOf(&frame) - heightOf(&borders)) / scale,
    };
}

/// Returns the top-left corner of `window`'s outer frame in points.
static WLPoint positionOf(const WLWindow *window) {
    RECT frame = frameOf(window);
    return inPoints(&frame, scaleOf(window->handle)).origin;
}

// Events

/// Dispatches an event to `window`'s handler.
static void emitEvent(WLWindow *window, WLWindowEvent event) {
    window->handler(window->context, &event);
}

/// Dispatches a kind-only event to `window`'s handler.
static void emitKind(WLWindow *window, WLWindowEventKind kind) {
    emitEvent(window, (WLWindowEvent){.kind = kind});
}

/// Emits a pointer enter or leave event if the cursor state changed.
static void updateMouse(WLWindow *window, bool isInside) {
    if (isInside != window->isMouseInside) {
        window->isMouseInside = isInside;
        emitKind(window, isInside ? WLWindowMouseEntered : WLWindowMouseLeft);
    }
}

/// Updates webview visibility; non-visible windows also clear mouse-inside state.
static void updateVisibility(WLWindow *window) {
    bool isVisible = window->isShown && window->state != WLDisplayMinimized;
    if (window->webView) {
        WLWebViewSetVisible(window->webView, isVisible);
    }
    if (!isVisible) {
        updateMouse(window, false);
    }
}

/// Emits a display state transition if `state` changed.
static void updateState(WLWindow *window, WLDisplayState state, WLWindowEventKind kind) {
    if (window->state != state) {
        window->state = state;
        updateVisibility(window);
        emitKind(window, kind);
    }
}

/// Updates layout and emits resize and display-state events following `WM_SIZE`.
static void didResize(WLWindow *window, WPARAM kind) {
    if (kind != SIZE_MINIMIZED) {
        if (window->webView) {
            WLWebViewFill(window->webView);
        }
        if (window->edges) {
            WLEdgesUpdate(window->edges);
        }
        if (!window->isReporting || window->isChangingFullScreen) {
            return;
        }
        WLSize size = contentSizeOf(window);
        if (size.width != window->reportedSize.width || size.height != window->reportedSize.height) {
            window->reportedSize = size;
            emitEvent(window, (WLWindowEvent){.kind = WLWindowResized, .size = size});
        }
    }
    switch (kind) {
    case SIZE_MINIMIZED:
        updateState(window, WLDisplayMinimized, WLWindowMinimized);
        break;
    case SIZE_MAXIMIZED:
        updateState(window, WLDisplayMaximized, WLWindowMaximized);
        break;
    case SIZE_RESTORED:
        if (window->isFullScreen) {
            // For Windows it's a normal window as large as the monitor.
            updateState(window, WLDisplayMaximized, WLWindowMaximized);
        }
        else {
            updateState(window, WLDisplayNormal, WLWindowRestored);
        }
        break;
    }
}

/// Emits a move event if the window moved (ignoring off-screen moves caused by minimising).
static void didMove(WLWindow *window) {
    if (!window->isReporting || window->isChangingFullScreen || IsIconic(window->handle)) {
        return;
    }
    WLPoint position = positionOf(window);
    if (position.x != window->reportedPosition.x || position.y != window->reportedPosition.y) {
        window->reportedPosition = position;
        emitEvent(window, (WLWindowEvent){.kind = WLWindowMoved, .position = position});
    }
}

/// Emits a focus gained or lost event when reporting is enabled.
static void didChangeFocus(WLWindow *window, bool hasFocus) {
    if (window->isReporting && hasFocus != window->hasFocus) {
        window->hasFocus = hasFocus;
        emitKind(window, hasFocus ? WLWindowFocused : WLWindowUnfocused);
    }
}

// Icons

/// Loads an `.ico` file at the system icon dimensions (`widthMetric` x `heightMetric`) for `dpi`, or `NULL` on
/// failure.
static HICON loadIcon(const wchar_t *path, int widthMetric, int heightMetric, UINT dpi) {
    return LoadImageW(
        NULL,
        path,
        IMAGE_ICON,
        GetSystemMetricsForDpi(widthMetric, dpi),
        GetSystemMetricsForDpi(heightMetric, dpi),
        LR_LOADFROMFILE
    );
}

/// Decodes a PNG with WIC and scales it proportionally, centred inside a `side` x `side` premultiplied-alpha bitmap
/// suitable for `CreateIconIndirect`.
HICON WLIconFromPNG(const uint8_t *png, size_t length, int side, HRESULT *failure) {
    IWICImagingFactory *factory = NULL;
    WLImage image = {0};
    IWICBitmapScaler *scaler = NULL;
    IWICFormatConverter *converter = NULL;
    HBITMAP color = NULL;
    HBITMAP mask = NULL;
    HICON icon = NULL;
    HRESULT result = E_INVALIDARG;
    if (length == 0 || side <= 0) {
        goto finish;
    }
    result = WLImagingFactoryCreate(&factory);
    if (FAILED(result)) {
        goto finish;
    }
    result = WLImageOpen(factory, png, length, NULL, &GUID_ContainerFormatPng, &image);
    if (FAILED(result)) {
        goto finish;
    }
    UINT width = 0;
    UINT height = 0;
    result = IWICBitmapFrameDecode_GetSize(image.frame, &width, &height);
    if (FAILED(result)) {
        goto finish;
    }
    if (width == 0 || height == 0) {
        result = WINCODEC_ERR_BADIMAGE;
        goto finish;
    }
    // Scale proportionally to fit within the `side` x `side` square.
    double ratio = (double)side / (width > height ? width : height);
    UINT scaledWidth = (UINT)lround(width * ratio);
    UINT scaledHeight = (UINT)lround(height * ratio);
    scaledWidth = scaledWidth < 1 ? 1 : scaledWidth;
    scaledHeight = scaledHeight < 1 ? 1 : scaledHeight;
    result = IWICImagingFactory_CreateBitmapScaler(factory, &scaler);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICBitmapScaler_Initialize(
        scaler,
        (IWICBitmapSource *)image.frame,
        scaledWidth,
        scaledHeight,
        WICBitmapInterpolationModeFant
    );
    if (FAILED(result)) {
        goto finish;
    }
    result = WLImageConvert(factory, (IWICBitmapSource *)scaler, &GUID_WICPixelFormat32bppPBGRA, &converter);
    if (FAILED(result)) {
        goto finish;
    }
    // Top-down 32-bit DIB, zero-initialised to transparent.
    BITMAPINFO info = {
        .bmiHeader = {
            .biSize = sizeof(BITMAPINFOHEADER),
            .biWidth = side,
            .biHeight = -side,
            .biPlanes = 1,
            .biBitCount = 32,
            .biCompression = BI_RGB,
        },
    };
    uint8_t *pixels = NULL;
    color = CreateDIBSection(NULL, &info, DIB_RGB_COLORS, (void **)&pixels, NULL, 0);
    if (!color || !pixels) {
        result = WLLastResult();
        goto finish;
    }
    UINT stride = (UINT)side * 4;
    memset(pixels, 0, (size_t)stride * side);
    UINT left = ((UINT)side - scaledWidth) / 2;
    UINT top = ((UINT)side - scaledHeight) / 2;
    result = IWICFormatConverter_CopyPixels(
        converter,
        NULL,
        stride,
        stride * (scaledHeight - 1) + scaledWidth * 4,
        pixels + (size_t)top * stride + (size_t)left * 4
    );
    if (FAILED(result)) {
        goto finish;
    }
    // Windows ignores the monochrome mask when an alpha channel is present, but `CreateIconIndirect` requires it.
    mask = CreateBitmap(side, side, 1, 1, NULL);
    if (!mask) {
        result = WLLastResult();
        goto finish;
    }
    ICONINFO iconInfo = {.fIcon = TRUE, .hbmMask = mask, .hbmColor = color};
    icon = CreateIconIndirect(&iconInfo);
    result = icon ? S_OK : WLLastResult();
finish:
    if (mask) {
        DeleteObject(mask);
    }
    if (color) {
        DeleteObject(color);
    }
    if (converter) {
        IWICFormatConverter_Release(converter);
    }
    if (scaler) {
        IWICBitmapScaler_Release(scaler);
    }
    WLImageClose(&image);
    if (factory) {
        IWICImagingFactory_Release(factory);
    }
    *failure = icon ? S_OK : result;
    return icon;
}

/// Builds a window `HICON` from `window->iconPNG` or `window->iconPath` at the DPI-scaled system metric size.
static HICON makeIcon(const WLWindow *window, int widthMetric, int heightMetric, UINT dpi, HRESULT *failure) {
    *failure = S_OK;
    if (window->iconPNG) {
        // Window icons are square, so width gives the target side length.
        return WLIconFromPNG(window->iconPNG, window->iconPNGLength, GetSystemMetricsForDpi(widthMetric, dpi), failure);
    }
    HICON icon = loadIcon(window->iconPath, widthMetric, heightMetric, dpi);
    if (!icon) {
        *failure = WLLastResult();
    }
    return icon;
}

/// Loads and applies both the large (taskbar / Alt+Tab) and small (title bar) icons for `dpi`. Keeps the existing
/// icons if loading fails.
static void applyIcons(WLWindow *window, UINT dpi) {
    if (!window->iconPath && !window->iconPNG) {
        return;
    }
    HRESULT failure = S_OK;
    HRESULT titleBarFailure = S_OK;
    HICON large = makeIcon(window, SM_CXICON, SM_CYICON, dpi, &failure);
    HICON titleBar = makeIcon(window, SM_CXSMICON, SM_CYSMICON, dpi, &titleBarFailure);
    if (!large || !titleBar) {
        if (window->iconPNG) {
            WLReport(
                WLProblemWarning,
                L"The icon's PNG image can't be used: 0x%08X",
                (unsigned)(large ? titleBarFailure : failure)
            );
        } else {
            WLReport(
                WLProblemWarning,
                L"The icon in %ls can't be read: 0x%08X",
                window->iconPath,
                (unsigned)(large ? titleBarFailure : failure)
            );
        }
        if (large) {
            DestroyIcon(large);
        }
        if (titleBar) {
            DestroyIcon(titleBar);
        }
        return;
    }
    HICON previousBig = window->bigIcon;
    HICON previousSmall = window->smallIcon;
    window->bigIcon = large;
    window->smallIcon = titleBar;
    SendMessageW(window->handle, WM_SETICON, ICON_BIG, (LPARAM)large);
    SendMessageW(window->handle, WM_SETICON, ICON_SMALL, (LPARAM)titleBar);
    // Safe to destroy the previous icons now that the window holds the new ones.
    if (previousBig) {
        DestroyIcon(previousBig);
    }
    if (previousSmall) {
        DestroyIcon(previousSmall);
    }
}

// Frame and sizing

/// Adjusts the client rectangle of a frameless window (clamping a maximised window's oversized bounds to the monitor's
/// work area).
static void fillFrame(const WLWindow *window, RECT *rectangle) {
    // Maximised windows extend off-screen by the invisible resize border thickness; clamp to the monitor work area.
    if (!IsZoomed(window->handle)) {
        return;
    }
    MONITORINFO screen = {.cbSize = sizeof(MONITORINFO)};
    if (GetMonitorInfoW(MonitorFromRect(rectangle, MONITOR_DEFAULTTONEAREST), &screen)) {
        *rectangle = screen.rcWork;
    }
}

/// Fills an opaque window's background with its brush, before the webview paints and wherever it doesn't.
static void paintBackground(const WLWindow *window, HDC context) {
    RECT content = {0};
    GetClientRect(window->handle, &content);
    FillRect(context, &content, window->background);
}

/// Fills the background of a window that is transparent or has a backdrop with black (interpreted by DWM as
/// transparent).
static void clearBackground(const WLWindow *window, HDC context) {
    RECT content = {0};
    GetClientRect(window->handle, &content);
    FillRect(context, &content, (HBRUSH)GetStockObject(BLACK_BRUSH));
}

/// Enforces the window's minimum and maximum content-size constraints during user resizing (`WM_GETMINMAXINFO`).
static void limitSize(const WLWindow *window, MINMAXINFO *information) {
    RECT borders = bordersOf(window);
    if (!window->hasFrame) {
        // Override Windows' default minimum track size, which reserves space for a title bar.
        information->ptMinTrackSize = (POINT){.x = 1, .y = 1};
    }
    if (window->isFullScreen) {
        // The window is as large as its monitor, whatever its limits.
        return;
    }
    if (window->minimum.width > 0 || window->minimum.height > 0) {
        information->ptMinTrackSize.x = pixels(window, window->minimum.width) + widthOf(&borders);
        information->ptMinTrackSize.y = pixels(window, window->minimum.height) + heightOf(&borders);
    }
    if (window->maximum.width > 0 || window->maximum.height > 0) {
        POINT smallest = information->ptMinTrackSize;
        information->ptMaxTrackSize.x = max(pixels(window, window->maximum.width) + widthOf(&borders), smallest.x);
        information->ptMaxTrackSize.y = max(pixels(window, window->maximum.height) + heightOf(&borders), smallest.y);
    }
}

// Menu bars

/// Resizes `window`'s content area while keeping its top-left frame corner fixed.
static void applyContentSize(const WLWindow *window, WLSize size);

void WLWindowChooseMenuItem(WLWindow *window, uint16_t identifier) {
    emitEvent(window, (WLWindowEvent){.kind = WLWindowMenuItemChosen, .item = identifier});
}

void WLWindowPressHotkey(WLWindow *window, uint16_t identifier) {
    emitEvent(window, (WLWindowEvent){.kind = WLWindowHotkeyPressed, .item = identifier});
}

void WLWindowApplyMenuBar(WLWindow *window, WLMenuBar *bar) {
    if (window->isInMenuLoop) {
        // Replacing or destroying an open `HMENU` would dismiss it while the user is interacting with it.
        if (window->pendingMenuBar) {
            WLMenuBarFree(window->pendingMenuBar);
        }
        window->pendingMenuBar = bar;
        return;
    }
    WLSize size = contentSizeOf(window);
    bool keepsSize = !window->isFullScreen && !IsIconic(window->handle) && !IsZoomed(window->handle);
    HMENU previous = window->menu;
    // Frameless windows cannot display a menu bar visually, though they still register its shortcuts.
    HMENU menu = window->hasFrame ? bar->menu : NULL;
    if (!menu && bar->menu) {
        DestroyMenu(bar->menu);
    }
    bar->menu = NULL;
    WLWindowFreeMenuBar(window);
    window->shortcuts = bar->shortcuts;
    window->shortcutCount = bar->shortcutCount;
    window->mnemonics = bar->mnemonics;
    bar->shortcuts = NULL;
    bar->mnemonics = NULL;
    WLMenuBarFree(bar);
    if (!menu && !previous) {
        return;
    }
    window->menu = menu;
    if (!window->isFullScreen) {
        SetMenu(window->handle, menu);
    }
    if (previous) {
        DestroyMenu(previous);
    }
    if (!keepsSize) {
        return;
    }
    WLSize now = contentSizeOf(window);
    if (now.width != size.width || now.height != size.height) {
        applyContentSize(window, size);
    }
}

// Attention

/// Calls `FlashWindowEx` with `flags` on `handle`.
static void flash(HWND handle, DWORD flags) {
    FLASHWINFO information = {.cbSize = sizeof information, .hwnd = handle, .dwFlags = flags};
    FlashWindowEx(&information);
}

/// Stops any active attention-request flashing for `window`.
static void stopAttention(WLWindow *window) {
    HWND button = window->attentionButton;
    if (!button) {
        return;
    }
    window->attentionButton = NULL;
    flash(window->handle, FLASHW_STOP);
    // The root owner window may have been destroyed since the request started.
    if (button != window->handle && IsWindow(button)) {
        flash(button, FLASHW_STOP);
    }
}

// Dynamic active-window ownership

/// Returns `true` if `window` is `owner` or is owned by `owner` (directly or transitively).
static bool isOwnedBy(HWND window, HWND owner) {
    for (HWND current = window; current; current = GetWindow(current, GW_OWNER)) {
        if (current == owner) {
            return true;
        }
    }
    return false;
}

/// Returns `true` if `window` takes priority over `other` as a dynamic owner: non-minimised windows beat minimised
/// ones, breaking ties by most recent activation.
static bool leadsBetter(const WLWindow *window, const WLWindow *other) {
    bool isMinimized = IsIconic(window->handle);
    bool isOtherMinimized = IsIconic(other->handle);
    if (isMinimized != isOtherMinimized) {
        return !isMinimized;
    }
    return window->activation > other->activation;
}

/// Finds the best eligible owner for `follower` among visible, previously activated non-tool windows not owned by
/// `follower`, or `NULL` if none qualify.
static HWND lastActive(const WLWindow *_Nullable follower) {
    const WLWindow *leader = NULL;
    for (const WLWindow *window = WLWindows; window; window = window->next) {
        bool canLead = !window->isToolWindow && window->isShown && window->activation > 0
            && !(follower && isOwnedBy(window->handle, follower->handle));
        if (canLead && (!leader || leadsBetter(window, leader))) {
            leader = window;
        }
    }
    return leader ? leader->handle : NULL;
}

/// Synchronises a dynamic follower's visibility with its owner's minimised state (matching Win32's native owned-window
/// behaviour even when ownership is reassigned dynamically).
static void matchOwner(WLWindow *follower) {
    HWND owner = GetWindow(follower->handle, GW_OWNER);
    bool isOwnerMinimized = owner && IsIconic(owner);
    if (isOwnerMinimized && follower->isShown && !follower->isHiddenWithOwner) {
        follower->isHiddenWithOwner = true;
        ShowWindow(follower->handle, SW_HIDE);
    }
    else if (!isOwnerMinimized && follower->isHiddenWithOwner) {
        follower->isHiddenWithOwner = false;
        if (follower->isShown) {
            ShowWindow(follower->handle, SW_SHOWNA);
        }
    }
}

/// Reassigns `follower`'s Win32 owner to `owner` (preventing ownership cycles) and syncs its minimised visibility.
///
/// - Parameter raises: Whether to raise `follower` in z-order because `owner` was just activated.
static void setOwner(WLWindow *follower, HWND _Nullable owner, bool raises) {
    if (GetWindow(follower->handle, GW_OWNER) != owner && !(owner && isOwnedBy(owner, follower->handle))) {
        // For top-level windows, `GWLP_HWNDPARENT` updates the Win32 owner.
        SetWindowLongPtrW(follower->handle, GWLP_HWNDPARENT, (LONG_PTR)owner);
        if (raises) {
            SetWindowPos(follower->handle, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        }
    }
    matchOwner(follower);
}

/// Ends attention flashing on `window` and, if it is not a tool window, updates dynamic followers to track it.
static void didActivate(WLWindow *window) {
    stopAttention(window);
    if (window->isToolWindow) {
        return;
    }
    window->activation = ++activations;
    for (WLWindow *follower = WLWindows; follower; follower = follower->next) {
        if (follower->followsActiveWindow) {
            setOwner(follower, window->handle, true);
        }
    }
}

/// Transfers any dynamic followers owned by a closing `window` (already unlinked from `WLWindows`) to the next eligible
/// owner, or `NULL`, so Windows does not destroy them along with `window`.
static void passFollowers(const WLWindow *window) {
    for (WLWindow *follower = WLWindows; follower; follower = follower->next) {
        if (follower->followsActiveWindow && GetWindow(follower->handle, GW_OWNER) == window->handle) {
            setOwner(follower, lastActive(follower), false);
        }
    }
}

/// Hides dynamic followers of `window` if it is minimised, or restores them if it no longer is.
///
/// Windows hides them by itself, but when one of them was active it then activates `window` just before minimising it,
/// and ``didActivate`` shows them again.
static void matchFollowers(const WLWindow *window) {
    for (WLWindow *follower = WLWindows; follower; follower = follower->next) {
        if (follower->followsActiveWindow && GetWindow(follower->handle, GW_OWNER) == window->handle) {
            matchOwner(follower);
        }
    }
}

// Full screen

/// Makes a window in full screen as large as its monitor.
static void coverMonitor(const WLWindow *window) {
    RECT area = screenOf(window).rcMonitor;
    SetWindowPos(
        window->handle,
        HWND_TOP,
        area.left,
        area.top,
        widthOf(&area),
        heightOf(&area),
        SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_FRAMECHANGED
    );
}

/// Reports the size, position and display state of `window` once it has entered or left full screen, and then `kind`.
static void didChangeFullScreen(WLWindow *window, WLWindowEventKind kind) {
    window->isChangingFullScreen = false;
    didMove(window);
    didResize(window, IsZoomed(window->handle) ? SIZE_MAXIMIZED : SIZE_RESTORED);
    emitKind(window, kind);
}

/// Removes the frame and menu bar of `window` and makes it cover its monitor.
static void enterFullScreen(WLWindow *window) {
    HWND handle = window->handle;
    if (window->isInMenuLoop) {
        EndMenu();
    }
    window->windowedPlacement = (WINDOWPLACEMENT){.length = sizeof(WINDOWPLACEMENT)};
    GetWindowPlacement(handle, &window->windowedPlacement);
    window->windowedStyle = GetWindowLongPtrW(handle, GWL_STYLE);
    window->isChangingFullScreen = true;
    window->isFullScreen = true;
    if (window->menu) {
        SetMenu(handle, NULL);
    }
    // Without `WS_MAXIMIZE`, which a maximised window has, Windows doesn't keep the window in the work area; without
    // `WS_MAXIMIZEBOX`, the user can't maximise it with the keyboard.
    LONG_PTR frame = WS_CAPTION | WS_THICKFRAME | WS_MAXIMIZE | WS_MAXIMIZEBOX;
    SetWindowLongPtrW(handle, GWL_STYLE, window->windowedStyle & ~frame);
    coverMonitor(window);
    didChangeFullScreen(window, WLWindowEnteredFullScreen);
}

/// Gives `window` back its frame, menu bar and placement from before it entered full screen.
static void exitFullScreen(WLWindow *window) {
    HWND handle = window->handle;
    window->isChangingFullScreen = true;
    window->isFullScreen = false;
    // Showing the window maximised sets `WS_MAXIMIZE` again.
    SetWindowLongPtrW(handle, GWL_STYLE, (window->windowedStyle & ~(LONG_PTR)WS_MAXIMIZE) | WS_VISIBLE);
    if (window->menu) {
        SetMenu(handle, window->menu);
    }
    WINDOWPLACEMENT placement = window->windowedPlacement;
    if (placement.showCmd != SW_SHOWMAXIMIZED) {
        // Unlike `SW_SHOWNORMAL`, doesn't activate the window.
        placement.showCmd = SW_SHOWNOACTIVATE;
    }
    SetWindowPlacement(handle, &placement);
    SetWindowPos(
        handle,
        NULL,
        0,
        0,
        0,
        0,
        SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_NOACTIVATE
    );
    didChangeFullScreen(window, WLWindowExitedFullScreen);
}

// Theme

/// `DWMWA_USE_IMMERSIVE_DARK_MODE` for Windows 10 20H1 and later; absent from older SDK headers.
#define IMMERSIVE_DARK_MODE 20
#if WindowsUndocumentedAPIs
/// The same attribute under the undocumented identifier that Windows 10 versions 1809 and 1903 answer to.
#define IMMERSIVE_DARK_MODE_LEGACY 19
#endif

/// Makes the title bar and the backdrop of `window` follow the system's app theme (dark or light).
///
/// Windows draws a light title bar unless the window asks for a dark one, even when the system is in dark mode. The
/// request is ignored on Windows versions without dark title bars.
static void applyTheme(const WLWindow *window) {
    if (!window->hasFrame && !window->hasBackdrop) {
        return;
    }
    BOOL dark = WLIsAppThemeDark();
    HRESULT result = DwmSetWindowAttribute(window->handle, IMMERSIVE_DARK_MODE, &dark, sizeof(dark));
#if WindowsUndocumentedAPIs
    if (FAILED(result)) {
        DwmSetWindowAttribute(window->handle, IMMERSIVE_DARK_MODE_LEGACY, &dark, sizeof(dark));
    }
#else
    (void)result;
#endif
}

// Message handling

/// Handles window messages for `window`.
///
/// - Returns: `true` if handled (with `*answer` set); `false` to fall through to `DefWindowProcW`.
static bool receive(WLWindow *window, UINT message, WPARAM wParam, LPARAM lParam, LRESULT *answer) {
    *answer = 0;
    switch (message) {
    case WM_COMMAND:
        // Menu commands have `lParam == 0` and notification code (`HIWORD(wParam)`) `0`.
        if (lParam != 0 || HIWORD(wParam) != 0) {
            return false;
        }
        WLWindowChooseMenuItem(window, LOWORD(wParam));
        return true;
    case WM_ENTERMENULOOP:
        window->isInMenuLoop = true;
        return false;
    case WM_EXITMENULOOP:
        window->isInMenuLoop = false;
        if (window->pendingMenuBar) {
            // Apply the deferred menu bar update once the menu loop finishes.
            PostMessageW(window->handle, WL_MENU_BAR_MESSAGE, 0, 0);
        }
        return false;
    case WL_MENU_BAR_MESSAGE:
        if (window->pendingMenuBar && !window->isInMenuLoop) {
            WLMenuBar *bar = window->pendingMenuBar;
            window->pendingMenuBar = NULL;
            WLWindowApplyMenuBar(window, bar);
        }
        return true;
    case WM_CLOSE:
        // Defer closing to the Swift delegate via ``WLWindowCloseRequested``.
        emitKind(window, WLWindowCloseRequested);
        return true;
    case WM_SYSCOMMAND:
        // The system menu would move a window in full screen off its monitor (low 4 bits are reserved by Windows).
        if ((wParam & 0xFFF0) == SC_MOVE && window->isFullScreen) {
            return true;
        }
        // Block Alt+F4 and taskbar close when `!window->canClose`.
        return (wParam & 0xFFF0) == SC_CLOSE && !window->canClose;
    case WM_GETMINMAXINFO:
        limitSize(window, (MINMAXINFO *)lParam);
        return true;
    case WM_WINDOWPOSCHANGING:
        // Skip default framing constraints on frameless windows; programmatic sizes are already clamped.
        return !window->hasFrame;
    case WM_NCCALCSIZE:
        if (!window->hasFrame) {
            fillFrame(window, (RECT *)lParam);
        }
        return !window->hasFrame;
    case WM_NCACTIVATE:
        if (!window->hasFrame) {
            // Passing `-1` prevents Windows from painting the hidden non-client frame on activation changes.
            *answer = DefWindowProcW(window->handle, message, wParam, -1);
        }
        return !window->hasFrame;
    case WM_ERASEBKGND:
        if (!window->isOpaque || window->hasBackdrop) {
            clearBackground(window, (HDC)wParam);
            *answer = 1;
            return true;
        }
        if (window->background) {
            paintBackground(window, (HDC)wParam);
            *answer = 1;
            return true;
        }
        return false;
    case WM_SIZE:
        if (wParam == SIZE_RESTORED && window->isFullScreen && window->state == WLDisplayMinimized) {
            // The monitor may have changed while the window was minimised.
            coverMonitor(window);
        }
        didResize(window, wParam);
        matchFollowers(window);
        return false;
    case WM_MOVE:
        if (window->webView) {
            WLWebViewParentMoved(window->webView);
        }
        didMove(window);
        return false;
    case WM_SETFOCUS:
        if (window->overlayFocus && IsWindowVisible(window->overlayFocus)
            && WLWindowHasInOverlay(window, window->overlayFocus)) {
            // Restore keyboard focus to the overlay control that held it before deactivation.
            HWND focus = window->overlayFocus;
            window->overlayFocus = NULL;
            SetFocus(focus);
        }
        else if (window->webView) {
            WLWebViewTakeFocus(window->webView);
        }
        return true;
    case WM_ACTIVATE:
        // `LOWORD(wParam)` indicates activation state; `HIWORD(wParam)` indicates minimised state.
        if (LOWORD(wParam) != WA_INACTIVE) {
            didActivate(window);
        }
        else {
            HWND focus = GetFocus();
            window->overlayFocus = WLWindowHasInOverlay(window, focus) ? focus : NULL;
        }
        didChangeFocus(window, LOWORD(wParam) != WA_INACTIVE);
        return false;
    case WM_SHOWWINDOW:
        // Track automatic hiding/showing triggered by an owner window being minimised or restored.
        if (lParam == SW_PARENTCLOSING) {
            window->isHiddenWithOwner = true;
        }
        else if (lParam == SW_PARENTOPENING) {
            window->isHiddenWithOwner = false;
        }
        return false;
    case WM_SETTINGCHANGE:
        // The system broadcasts `"ImmersiveColorSet"` when the user switches between light and dark mode.
        if (lParam && wcscmp((const wchar_t *)lParam, L"ImmersiveColorSet") == 0) {
            applyTheme(window);
            if (window->menu) {
                DrawMenuBar(window->handle);
            }
        }
        return false;
    case WM_DISPLAYCHANGE:
        if (window->isFullScreen && !IsIconic(window->handle)) {
            coverMonitor(window);
        }
        return false;
    case WM_DPICHANGED: {
        const RECT *frame = (const RECT *)lParam;
        if (window->isFullScreen) {
            coverMonitor(window);
        }
        else if (!window->isChangingFullScreen) {
            // Apply Windows' suggested frame rectangle to preserve size in points. A window leaving full screen for
            // the monitor it was on already has its size there.
            SetWindowPos(
                window->handle,
                NULL,
                frame->left,
                frame->top,
                widthOf(frame),
                heightOf(frame),
                SWP_NOZORDER | SWP_NOACTIVATE
            );
        }
        WLWindowPlaceOverlays(window);
        // `LOWORD(wParam)` holds the new monitor DPI.
        applyIcons(window, LOWORD(wParam));
        return true;
    }
    default:
        return false;
    }
}

/// Win32 window procedure; `window` may be destroyed during `DefWindowProcW`.
static LRESULT CALLBACK windowProcedure(HWND handle, UINT message, WPARAM wParam, LPARAM lParam) {
    WLWindow *window = (WLWindow *)GetWindowLongPtrW(handle, GWLP_USERDATA);
    LRESULT answer;
    if (window
        && (WLDarkMenuBarReceive(window, message, wParam, lParam, &answer)
            || receive(window, message, wParam, lParam, &answer))) {
        return answer;
    }
    return DefWindowProcW(handle, message, wParam, lParam);
}

// Creation

/// Computes Win32 window style flags from `options`.
static DWORD styleOf(const WLWindowOptions *options) {
    bool canMaximize = options->canMaximize && options->canResize;
    // Keep `WS_OVERLAPPED | WS_CAPTION` even on frameless windows so Windows preserves standard animations and snap
    // behaviour; `WM_NCCALCSIZE` lets the client area cover the entire frame.
    DWORD style = WS_OVERLAPPED | WS_CAPTION;
    if (options->isOpaque && options->backdrop == WLBackdropNone) {
        // Windows that are transparent or have a backdrop skip `WS_CLIPCHILDREN`, so that the black that DWM replaces
        // is painted under the webview too.
        style |= WS_CLIPCHILDREN;
    }
    if (options->canResize) {
        style |= WS_THICKFRAME;
    }
    if (options->canMinimize) {
        style |= WS_MINIMIZEBOX;
    }
    if (canMaximize) {
        style |= WS_MAXIMIZEBOX;
    }
    if (options->canClose || options->canMinimize || canMaximize) {
        // `WS_SYSMENU` enables title-bar buttons (including Close); omit it when none are enabled.
        style |= WS_SYSMENU;
    }
    return style;
}

/// Computes Win32 extended style flags from `options`.
static DWORD extendedStyleOf(const WLWindowOptions *options) {
    return (options->isToolWindow ? WS_EX_TOOLWINDOW : 0) | (options->isTopmost ? WS_EX_TOPMOST : 0);
}

/// Asks DWM to draw `backdrop` behind the whole of the window `handle`.
///
/// - Returns: Whether DWM draws it: `false` for no backdrop, and before Windows 11 version 22H2, whose DWM was the
///   first to know the attribute.
static bool applyBackdrop(HWND handle, WLBackdrop backdrop) {
    enum DWM_SYSTEMBACKDROP_TYPE type = DWMSBT_NONE;
    switch (backdrop) {
    case WLBackdropNone:
        return false;
    case WLBackdropMainWindow:
        type = DWMSBT_MAINWINDOW;
        break;
    case WLBackdropTabbedWindow:
        type = DWMSBT_TABBEDWINDOW;
        break;
    case WLBackdropTransientWindow:
        type = DWMSBT_TRANSIENTWINDOW;
        break;
    }
    return SUCCEEDED(DwmSetWindowAttribute(handle, DWMWA_SYSTEMBACKDROP_TYPE, &type, sizeof(type)));
}

/// Configures window shadow, transparency, and frameless appearance via DWM.
static void applyAppearance(const WLWindow *window) {
    HWND handle = window->handle;
    if (!window->isOpaque || window->hasBackdrop) {
        // An empty blur region enables per-pixel alpha transparency without blur.
        HRGN region = CreateRectRgn(0, 0, -1, -1);
        DWM_BLURBEHIND blur = {.dwFlags = DWM_BB_ENABLE | DWM_BB_BLURREGION, .fEnable = TRUE, .hRgnBlur = region};
        WLCheck(DwmEnableBlurBehindWindow(handle, &blur), L"DwmEnableBlurBehindWindow");
        DeleteObject(region);
    }
    if (window->hasFrame) {
        return;
    }
    if (window->isOpaque || window->hasBackdrop) {
        // Extending 1px of frame into the client area enables the standard DWM drop shadow on frameless windows.
        MARGINS margins = {.cyTopHeight = 1};
        WLCheck(DwmExtendFrameIntoClientArea(handle, &margins), L"DwmExtendFrameIntoClientArea");
    }
    else {
        // Disable Windows 11 automatic corner rounding and border tinting on transparent windows.
        DWORD corners = DWMWCP_DONOTROUND;
        COLORREF border = DWMWA_COLOR_NONE;
        DwmSetWindowAttribute(handle, DWMWA_WINDOW_CORNER_PREFERENCE, &corners, sizeof(corners));
        DwmSetWindowAttribute(handle, DWMWA_BORDER_COLOR, &border, sizeof(border));
    }
    SetWindowPos(
        handle,
        NULL,
        0,
        0,
        0,
        0,
        SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE
    );
}

/// Resizes `window`'s content area while keeping its top-left frame corner fixed.
static void applyContentSize(const WLWindow *window, WLSize size) {
    RECT borders = bordersOf(window);
    SetWindowPos(
        window->handle,
        NULL,
        0,
        0,
        pixels(window, size.width) + widthOf(&borders),
        pixels(window, size.height) + heightOf(&borders),
        SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE
    );
}

/// Synchronous creation request executed on the windows thread.
typedef struct {
    const WLWindowOptions *options;
    WLWindowHandler handler;
    void *context;
    WLWindow *window;
    HRESULT result;
} Creation;

/// Creates the Win32 window and initialises its `WLWindow` state.
static void create(void *payload) {
    Creation *creation = payload;
    const WLWindowOptions *options = creation->options;
    WLRegisterClass(L"SwiftDuet.Window", (HBRUSH)(COLOR_WINDOW + 1), windowProcedure);
    HWND owner = options->owner ? options->owner->handle : NULL;
    bool followsActiveWindow = options->followsActiveWindow && !owner;
    if (followsActiveWindow) {
        owner = lastActive(NULL);
    }
    HWND handle = WLMakeWindow(
        L"SwiftDuet.Window",
        options->title,
        styleOf(options),
        extendedStyleOf(options),
        // For non-child windows, `CreateWindowExW`'s `hWndParent` parameter sets the owner window.
        owner
    );
    if (!handle) {
        creation->result = WLLastResult();
        return;
    }
    WLWindow *window = WLNew(WLWindow);
    window->handle = handle;
    window->handler = creation->handler;
    window->context = creation->context;
    window->minimum = options->minimumContentSize;
    window->maximum = options->maximumContentSize;
    window->hasFrame = options->hasFrame;
    window->canClose = options->canClose;
    window->isOpaque = options->isOpaque;
    if (options->isOpaque && options->hasBackgroundColor) {
        uint32_t color = options->backgroundColor;
        window->background = CreateSolidBrush(RGB((color >> 16) & 0xFF, (color >> 8) & 0xFF, color & 0xFF));
    }
    window->isToolWindow = options->isToolWindow;
    window->followsActiveWindow = followsActiveWindow;
    window->iconPath = WLCopy(options->iconPath);
    if (options->iconPNG && options->iconPNGLength > 0) {
        window->iconPNG = WLAllocate(options->iconPNGLength);
        memcpy(window->iconPNG, options->iconPNG, options->iconPNGLength);
        window->iconPNGLength = options->iconPNGLength;
    }
    window->edges = !options->hasFrame && options->canResize ? WLEdgesCreate(handle) : NULL;
    window->next = WLWindows;
    WLWindows = window;

    // Attach `window` before configuring appearance/size so subsequent messages reach `receive`.
    SetWindowLongPtrW(handle, GWLP_USERDATA, (LONG_PTR)window);
    window->hasBackdrop = applyBackdrop(handle, options->backdrop);
    applyAppearance(window);
    applyTheme(window);
    applyIcons(window, GetDpiForWindow(handle));
    applyContentSize(window, options->contentSize);
    if (!options->canClose) {
        EnableMenuItem(GetSystemMenu(handle, FALSE), SC_CLOSE, MF_BYCOMMAND | MF_GRAYED);
    }
    WLMouseStart();
    creation->window = window;
    creation->result = S_OK;
}

WLResult WLWindowCreate(
    const WLWindowOptions *options,
    WLWindowHandler handler,
    void *context,
    WLWindow **window
) {
    Creation creation = {.options = options, .handler = handler, .context = context, .result = E_ABORT};
    HRESULT result = WLStart();
    if (SUCCEEDED(result)) {
        WLRun(create, &creation);
        result = creation.result;
    }
    *window = creation.window;
    return result;
}

// Destruction

/// Destroys the native Win32 window and frees its associated resources.
static void finish(WLWindow *window) {
    DestroyWindow(window->handle);
    if (window->isFullScreen && window->menu) {
        DestroyMenu(window->menu);
    }
    WLWindowFreeMenuBar(window);
    free(window->hotkeys);
    if (window->bigIcon) {
        DestroyIcon(window->bigIcon);
    }
    if (window->smallIcon) {
        DestroyIcon(window->smallIcon);
    }
    if (window->background) {
        DeleteObject(window->background);
    }
    free(window->iconPath);
    free(window->iconPNG);
    free(window);
}

void WLWindowEnd(WLWindow *window) {
    SetWindowLongPtrW(window->handle, GWLP_USERDATA, 0);
    for (WLWindow **link = &WLWindows; *link; link = &(*link)->next) {
        if (*link == window) {
            *link = window->next;
            break;
        }
    }
    passFollowers(window);
    stopAttention(window);
    WLWindowParkOverlays(window);
    if (window->webView) {
        WLWebViewClose(window->webView);
        window->webView = NULL;
    }
    emitKind(window, WLWindowDestroyed);
    if (window->dialogs == 0) {
        finish(window);
        return;
    }
    // Defer freeing until open dialogs finish using this window as their owner.
    window->isEnding = true;
    ShowWindow(window->handle, SW_HIDE);
}

void WLWindowDialogStarted(WLWindow *window) {
    window->dialogs += 1;
}

void WLWindowDialogEnded(WLWindow *window) {
    window->dialogs -= 1;
    if (window->dialogs == 0 && window->isEnding) {
        finish(window);
    }
}

/// Destroys `payload` (`WLWindow *`) on the windows thread.
static void destroy(void *payload) {
    WLWindowEnd(payload);
}

void WLWindowDestroy(WLWindow *window) {
    WLRun(destroy, window);
}

// Window operations

/// Generic asynchronous call payload for window mutations.
typedef struct {
    WLWindow *window;
    double first;
    double second;
    wchar_t *text;
} Call;

/// Heap-allocates a `Call` and posts `work` to the windows thread.
static void post(WLWork work, WLWindow *window, double first, double second, const wchar_t *text) {
    Call *call = WLNew(Call);
    *call = (Call){.window = window, .first = first, .second = second, .text = WLCopy(text)};
    WLPost(work, call);
}

/// Unpacks and frees a heap-allocated `Call`.
static Call take(void *payload) {
    Call call = *(Call *)payload;
    free(payload);
    return call;
}

/// Enables size, position, and focus event reporting from the current geometry baseline.
static void startReporting(void *payload) {
    WLWindow *window = take(payload).window;
    window->reportedSize = contentSizeOf(window);
    window->reportedPosition = positionOf(window);
    window->isReporting = true;
}

void WLWindowStartReporting(WLWindow *window) {
    post(startReporting, window, 0, 0, NULL);
}

/// Sets the window's title bar text.
static void setTitle(void *payload) {
    Call call = take(payload);
    SetWindowTextW(call.window->handle, call.text);
    free(call.text);
}

void WLWindowSetTitle(WLWindow *window, const uint16_t *title) {
    post(setTitle, window, 0, 0, title);
}

/// Resizes the window's content area.
static void setContentSize(void *payload) {
    Call call = take(payload);
    if (call.window->isFullScreen) {
        return;
    }
    applyContentSize(call.window, (WLSize){.width = call.first, .height = call.second});
}

void WLWindowSetContentSize(WLWindow *window, WLSize size) {
    post(setContentSize, window, size.width, size.height, NULL);
}

/// Moves the window to the requested frame position.
static void setPosition(void *payload) {
    Call call = take(payload);
    if (call.window->isFullScreen) {
        return;
    }
    SetWindowPos(
        call.window->handle,
        NULL,
        pixels(call.window, call.first),
        pixels(call.window, call.second),
        0,
        0,
        SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE
    );
}

void WLWindowSetPosition(WLWindow *window, WLPoint position) {
    post(setPosition, window, position.x, position.y, NULL);
}

/// Shows `window` and updates webview visibility.
static void showWindow(WLWindow *window) {
    window->isShown = true;
    window->isHiddenWithOwner = false;
    ShowWindow(window->handle, SW_SHOW);
    updateVisibility(window);
}

/// Shows a window on the windows thread.
static void show(void *payload) {
    showWindow(take(payload).window);
}

void WLWindowShow(WLWindow *window) {
    post(show, window, 0, 0, NULL);
}

/// Restores (if minimised), shows, and foregrounds a window.
static void activate(void *payload) {
    WLWindow *window = take(payload).window;
    if (IsIconic(window->handle)) {
        ShowWindow(window->handle, SW_RESTORE);
    }
    showWindow(window);
    SetForegroundWindow(window->handle);
}

void WLWindowActivate(WLWindow *window) {
    post(activate, window, 0, 0, NULL);
}

/// Hides a window and updates webview visibility.
static void hide(void *payload) {
    WLWindow *window = take(payload).window;
    window->isShown = false;
    window->isHiddenWithOwner = false;
    ShowWindow(window->handle, SW_HIDE);
    updateVisibility(window);
}

void WLWindowHide(WLWindow *window) {
    post(hide, window, 0, 0, NULL);
}

/// Returns `true` if `window` is logically shown (even if minimised, excluding windows hidden with a minimised owner).
static bool isShownOrMinimized(const WLWindow *window) {
    return window->isShown && !window->isHiddenWithOwner;
}

/// Minimises `window` if visible and configured with a minimise box.
static void minimize(void *payload) {
    WLWindow *window = take(payload).window;
    bool canMinimize = GetWindowLongPtrW(window->handle, GWL_STYLE) & WS_MINIMIZEBOX;
    if (isShownOrMinimized(window) && canMinimize && !IsIconic(window->handle)) {
        ShowWindow(window->handle, SW_MINIMIZE);
    }
}

void WLWindowMinimize(WLWindow *window) {
    post(minimize, window, 0, 0, NULL);
}

/// Maximises `window` if visible and configured with a maximise box.
static void maximize(void *payload) {
    WLWindow *window = take(payload).window;
    bool canMaximize = GetWindowLongPtrW(window->handle, GWL_STYLE) & WS_MAXIMIZEBOX;
    if (isShownOrMinimized(window) && canMaximize && !IsZoomed(window->handle)) {
        ShowWindow(window->handle, SW_MAXIMIZE);
    }
}

void WLWindowMaximize(WLWindow *window) {
    post(maximize, window, 0, 0, NULL);
}

/// Restores `window` from minimised, full-screen or maximised state.
static void restore(void *payload) {
    WLWindow *window = take(payload).window;
    if (!isShownOrMinimized(window)) {
        return;
    }
    if (window->isFullScreen && !IsIconic(window->handle)) {
        exitFullScreen(window);
    }
    else if (IsIconic(window->handle) || IsZoomed(window->handle)) {
        ShowWindow(window->handle, SW_RESTORE);
    }
}

void WLWindowRestore(WLWindow *window) {
    post(restore, window, 0, 0, NULL);
}

/// Restores `window` if it's minimised, so that it can enter or leave full screen.
static void unminimize(const WLWindow *window) {
    if (IsIconic(window->handle)) {
        ShowWindow(window->handle, SW_RESTORE);
    }
}

/// Takes `window` into full screen if visible and resizable.
static void requestFullScreen(void *payload) {
    WLWindow *window = take(payload).window;
    bool canResize = GetWindowLongPtrW(window->handle, GWL_STYLE) & WS_THICKFRAME;
    if (isShownOrMinimized(window) && canResize && !window->isFullScreen) {
        unminimize(window);
        enterFullScreen(window);
    }
}

void WLWindowEnterFullScreen(WLWindow *window) {
    post(requestFullScreen, window, 0, 0, NULL);
}

/// Takes `window` out of full screen if visible.
static void leaveFullScreen(void *payload) {
    WLWindow *window = take(payload).window;
    if (isShownOrMinimized(window) && window->isFullScreen) {
        unminimize(window);
        exitFullScreen(window);
    }
}

void WLWindowExitFullScreen(WLWindow *window) {
    post(leaveFullScreen, window, 0, 0, NULL);
}

/// Requests or cancels user attention on `window`.
static void requestAttention(void *payload) {
    Call call = take(payload);
    WLWindow *window = call.window;
    WLAttention attention = (WLAttention)call.first;
    stopAttention(window);
    if (attention == WLAttentionNone || GetForegroundWindow() == window->handle) {
        return;
    }
    // Owned windows lack their own taskbar button; flash their root owner's button instead.
    HWND button = GetAncestor(window->handle, GA_ROOTOWNER);
    if (!button) {
        button = window->handle;
    }
    // Flash until the window comes to the foreground.
    if (attention == WLAttentionCritical) {
        flash(window->handle, (button == window->handle ? FLASHW_ALL : FLASHW_CAPTION) | FLASHW_TIMERNOFG);
    }
    if (attention == WLAttentionInformational || button != window->handle) {
        flash(button, FLASHW_TRAY | FLASHW_TIMERNOFG);
    }
    window->attentionButton = button;
}

void WLWindowRequestAttention(WLWindow *window, WLAttention attention) {
    post(requestAttention, window, attention, 0, NULL);
}

/// Synchronous geometry query payload for ``WLWindowGetGeometry``.
typedef struct {
    const WLWindow *window;
    WLWindowGeometry geometry;
} Question;

/// Populates `question->geometry` on the windows thread.
static void measure(void *payload) {
    Question *question = payload;
    const WLWindow *window = question->window;
    double scale = scaleOf(window->handle);
    RECT frame = frameOf(window);
    RECT borders = bordersOf(window);
    RECT area = screenOf(window).rcWork;
    question->geometry = (WLWindowGeometry){
        .contentSize = contentSizeOf(window),
        .frame = inPoints(&frame, scale),
        .screenArea = inPoints(&area, scale),
        .largestContentSize = {
            .width = (widthOf(&area) - widthOf(&borders)) / scale,
            .height = (heightOf(&area) - heightOf(&borders)) / scale,
        },
    };
}

WLWindowGeometry WLWindowGetGeometry(WLWindow *window) {
    Question question = {.window = window};
    WLRun(measure, &question);
    return question.geometry;
}

void *WLWindowGetHandle(WLWindow *window) {
    // Immutable for the window's lifetime.
    return window->handle;
}

bool WLWindowHasBackdrop(const WLWindow *window) {
    // Immutable for the window's lifetime.
    return window->hasBackdrop;
}

// Mouse tracking and title-bar dragging

/// Returns `true` if screen-space `point` (in pixels) lies over `window`'s content area and is not occluded by another
/// top-level window.
static bool containsPoint(const WLWindow *window, POINT point) {
    // WebView2's child HWNDs share `window->handle` as their root ancestor.
    if (GetAncestor(WindowFromPoint(point), GA_ROOT) != window->handle) {
        return false;
    }
    RECT content = {0};
    ScreenToClient(window->handle, &point);
    GetClientRect(window->handle, &content);
    return PtInRect(&content, point);
}

void WLWindowMouseMoved(WLWindow *window, POINT point) {
    updateMouse(window, containsPoint(window, point));
}

/// Returns `true` if the physical primary mouse button is currently pressed (accounting for swapped left/right mouse
/// buttons).
static bool isMousePressed(void) {
    return GetAsyncKeyState(GetSystemMetrics(SM_SWAPBUTTON) ? VK_RBUTTON : VK_LBUTTON) < 0;
}

/// Initiates a window drag (1 click) or toggle-maximise (2 clicks) when triggered by a genuine press inside the window.
static void pressTitleBar(void *payload) {
    Call call = take(payload);
    HWND handle = call.window->handle;
    POINT mouse = {0};
    GetCursorPos(&mouse);
    // A window in full screen has no title bar to drag it by.
    if (call.window->isFullScreen || !isMousePressed() || !containsPoint(call.window, mouse)) {
        return;
    }
    switch ((int)call.first) {
    case 1:
        // Release WebView2's mouse capture and forward a caption hit-test drag to the parent window.
        ReleaseCapture();
        PostMessageW(handle, WM_NCLBUTTONDOWN, HTCAPTION, MAKELPARAM(mouse.x, mouse.y));
        break;
    case 2:
        if (GetWindowLongPtrW(handle, GWL_STYLE) & WS_MAXIMIZEBOX) {
            ShowWindow(handle, IsZoomed(handle) ? SW_RESTORE : SW_MAXIMIZE);
        }
        break;
    }
}

void WLWindowPressTitleBar(WLWindow *window, int32_t clicks) {
    post(pressTitleBar, window, clicks, 0, NULL);
}

// Z-order above the webview

void WLWindowRaiseFront(WLWindow *window) {
    WLWindowRaiseOverlays(window);
    if (window->edges) {
        WLEdgesUpdate(window->edges);
    }
}
