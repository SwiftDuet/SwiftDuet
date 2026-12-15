// The windows.

#include "Internal.h"
#include <dwmapi.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <wincodec.h>

WLWindow *WLWindows;

/// The number of activations of the windows that others can follow, which orders them.
static uint64_t activations;

// Measures

/// The number of pixels in a point, on a window's screen.
static double scaleOf(HWND handle) {
    return GetDpiForWindow(handle) / (double)USER_DEFAULT_SCREEN_DPI;
}

/// A length in points, in whole pixels.
static LONG pixels(const WLWindow *window, double points) {
    return lround(points * scaleOf(window->handle));
}

/// The width of a rectangle.
static LONG widthOf(const RECT *rectangle) {
    return rectangle->right - rectangle->left;
}

/// The height of a rectangle.
static LONG heightOf(const RECT *rectangle) {
    return rectangle->bottom - rectangle->top;
}

/// A rectangle in pixels, in points.
static WLRect inPoints(const RECT *rectangle, double scale) {
    return (WLRect){
        .origin = {.x = rectangle->left / scale, .y = rectangle->top / scale},
        .size = {.width = widthOf(rectangle) / scale, .height = heightOf(rectangle) / scale},
    };
}

/// A window's screen, or the closest one.
static MONITORINFO screenOf(const WLWindow *window) {
    MONITORINFO screen = {.cbSize = sizeof(MONITORINFO)};
    GetMonitorInfoW(MonitorFromWindow(window->handle, MONITOR_DEFAULTTONEAREST), &screen);
    return screen;
}

/// A window's frame, in pixels, or the one it goes back to if it's minimised.
static RECT frameOf(const WLWindow *window) {
    RECT frame = {0};
    if (!IsIconic(window->handle)) {
        GetWindowRect(window->handle, &frame);
        return frame;
    }
    WINDOWPLACEMENT placement = {.length = sizeof(WINDOWPLACEMENT)};
    GetWindowPlacement(window->handle, &placement);
    // A placement is measured from the visible area, rather than from the screen.
    frame = placement.rcNormalPosition;
    MONITORINFO screen = screenOf(window);
    OffsetRect(&frame, screen.rcWork.left - screen.rcMonitor.left, screen.rcWork.top - screen.rcMonitor.top);
    return frame;
}

/// How far the frame goes beyond the content area on each side, in pixels: the left and top are negative.
static RECT bordersOf(const WLWindow *window) {
    RECT borders = {0};
    if (window->hasFrame) {
        // The menu bar, if there's one, is part of the frame. A menu bar on several lines is taken as a single one.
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

/// The size of the content area, or the one it goes back to if the window is minimised.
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

/// The top-left corner of the frame.
static WLPoint positionOf(const WLWindow *window) {
    RECT frame = frameOf(window);
    return inPoints(&frame, scaleOf(window->handle)).origin;
}

// Events

/// Passes an event to the window's handler.
static void emitEvent(WLWindow *window, WLWindowEvent event) {
    window->handler(window->context, &event);
}

/// Passes an event with only a kind to the window's handler.
static void emitKind(WLWindow *window, WLWindowEventKind kind) {
    emitEvent(window, (WLWindowEvent){.kind = kind});
}

/// The mouse entered or left the content area.
static void updateMouse(WLWindow *window, bool isInside) {
    if (isInside != window->isMouseInside) {
        window->isMouseInside = isInside;
        emitKind(window, isInside ? WLWindowMouseEntered : WLWindowMouseLeft);
    }
}

/// Tells the webview whether the window can be seen. A window that can't doesn't have the mouse inside.
static void updateVisibility(WLWindow *window) {
    bool isVisible = window->isShown && window->state != WLDisplayMinimized;
    if (window->webView) {
        WLWebViewSetVisible(window->webView, isVisible);
    }
    if (!isVisible) {
        updateMouse(window, false);
    }
}

/// Reports a change of the display state.
static void updateState(WLWindow *window, WLDisplayState state, WLWindowEventKind kind) {
    if (window->state != state) {
        window->state = state;
        updateVisibility(window);
        emitKind(window, kind);
    }
}

/// Reports changes of size, and whether the window was minimised, maximised or restored.
static void didResize(WLWindow *window, WPARAM kind) {
    if (kind != SIZE_MINIMIZED) {
        if (window->webView) {
            WLWebViewFill(window->webView);
        }
        if (window->edges) {
            WLEdgesUpdate(window->edges);
        }
        if (!window->isReporting) {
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
        updateState(window, WLDisplayNormal, WLWindowRestored);
        break;
    }
}

/// Reports changes of position. Minimising a window moves it off the screen, which doesn't count.
static void didMove(WLWindow *window) {
    if (!window->isReporting || IsIconic(window->handle)) {
        return;
    }
    WLPoint position = positionOf(window);
    if (position.x != window->reportedPosition.x || position.y != window->reportedPosition.y) {
        window->reportedPosition = position;
        emitEvent(window, (WLWindowEvent){.kind = WLWindowMoved, .position = position});
    }
}

/// Reports that the window gained or lost the keyboard's focus.
static void didChangeFocus(WLWindow *window, bool hasFocus) {
    if (window->isReporting && hasFocus != window->hasFocus) {
        window->hasFocus = hasFocus;
        emitKind(window, hasFocus ? WLWindowFocused : WLWindowUnfocused);
    }
}

// Icons

/// Reads the icon in a file in the size that a pair of the system's metrics gives on a screen of the given scale, or
/// `NULL` if it can't.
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

/// The image is decoded by the Windows Imaging Component and scaled with its proportions, centred, to a bitmap with
/// premultiplied alpha, which is what `CreateIconIndirect` takes.
HICON WLIconFromPNG(const uint8_t *png, size_t length, int side, HRESULT *failure) {
    IWICImagingFactory *factory = NULL;
    IWICStream *stream = NULL;
    IWICBitmapDecoder *decoder = NULL;
    IWICBitmapFrameDecode *frame = NULL;
    IWICBitmapScaler *scaler = NULL;
    IWICFormatConverter *converter = NULL;
    HBITMAP color = NULL;
    HBITMAP mask = NULL;
    HICON icon = NULL;
    HRESULT result = E_INVALIDARG;
    if (length == 0 || length > MAXDWORD || side <= 0) {
        goto finish;
    }
    result = CoCreateInstance(
        &CLSID_WICImagingFactory,
        NULL,
        CLSCTX_INPROC_SERVER,
        &IID_IWICImagingFactory,
        (void **)&factory
    );
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICImagingFactory_CreateStream(factory, &stream);
    if (FAILED(result)) {
        goto finish;
    }
    // The stream doesn't copy the bytes, and lives only as long as this function.
    result = IWICStream_InitializeFromMemory(stream, (BYTE *)png, (DWORD)length);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICImagingFactory_CreateDecoderFromStream(
        factory,
        (IStream *)stream,
        NULL,
        WICDecodeMetadataCacheOnDemand,
        &decoder
    );
    if (FAILED(result)) {
        goto finish;
    }
    // The decoder recognises other formats too, but the icon is a PNG.
    GUID format;
    result = IWICBitmapDecoder_GetContainerFormat(decoder, &format);
    if (FAILED(result)) {
        goto finish;
    }
    if (!IsEqualGUID(&format, &GUID_ContainerFormatPng)) {
        result = WINCODEC_ERR_UNKNOWNIMAGEFORMAT;
        goto finish;
    }
    result = IWICBitmapDecoder_GetFrame(decoder, 0, &frame);
    if (FAILED(result)) {
        goto finish;
    }
    UINT width = 0;
    UINT height = 0;
    result = IWICBitmapFrameDecode_GetSize(frame, &width, &height);
    if (FAILED(result)) {
        goto finish;
    }
    if (width == 0 || height == 0) {
        result = WINCODEC_ERR_BADIMAGE;
        goto finish;
    }
    // The size that fits in the square, in the image's proportions.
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
        (IWICBitmapSource *)frame,
        scaledWidth,
        scaledHeight,
        WICBitmapInterpolationModeFant
    );
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICImagingFactory_CreateFormatConverter(factory, &converter);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICFormatConverter_Initialize(
        converter,
        (IWICBitmapSource *)scaler,
        &GUID_WICPixelFormat32bppPBGRA,
        WICBitmapDitherTypeNone,
        NULL,
        0.0,
        WICBitmapPaletteTypeCustom
    );
    if (FAILED(result)) {
        goto finish;
    }
    // A bitmap whose first row is the top one, which starts transparent.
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
    // With an alpha channel, the system ignores the mask, but it must exist.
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
    if (frame) {
        IWICBitmapFrameDecode_Release(frame);
    }
    if (decoder) {
        IWICBitmapDecoder_Release(decoder);
    }
    if (stream) {
        IWICStream_Release(stream);
    }
    if (factory) {
        IWICImagingFactory_Release(factory);
    }
    *failure = icon ? S_OK : result;
    return icon;
}

/// Makes the window's icon in the size that a pair of the system's metrics gives on a screen of the given scale, from
/// its PNG image or else from its file, or `NULL` if it can't, with the reason in `failure`.
static HICON makeIcon(const WLWindow *window, int widthMetric, int heightMetric, UINT dpi, HRESULT *failure) {
    *failure = S_OK;
    if (window->iconPNG) {
        // Icons are square, so the width says it.
        return WLIconFromPNG(window->iconPNG, window->iconPNGLength, GetSystemMetricsForDpi(widthMetric, dpi), failure);
    }
    HICON icon = loadIcon(window->iconPath, widthMetric, heightMetric, dpi);
    if (!icon) {
        *failure = WLLastResult();
    }
    return icon;
}

/// Gives a window its icon, in the sizes that a screen of the given scale needs: the big one is that of the taskbar and
/// Alt+Tab, and the small one is that of the title bar. If the icon can't be made, the window keeps the icons it has.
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
    // The window no longer shows them.
    if (previousBig) {
        DestroyIcon(previousBig);
    }
    if (previousSmall) {
        DestroyIcon(previousSmall);
    }
}

// The frame

/// Makes the content area of a window without a frame as large as the window, whose rectangle it's given.
static void fillFrame(const WLWindow *window, RECT *rectangle) {
    // The frame of a maximised window goes beyond its screen.
    if (!IsZoomed(window->handle)) {
        return;
    }
    MONITORINFO screen = {.cbSize = sizeof(MONITORINFO)};
    if (GetMonitorInfoW(MonitorFromRect(rectangle, MONITOR_DEFAULTTONEAREST), &screen)) {
        *rectangle = screen.rcWork;
    }
}

/// Paints the background of a window that isn't opaque with the colour that the system takes for transparent.
static void clearBackground(const WLWindow *window, HDC context) {
    RECT content = {0};
    GetClientRect(window->handle, &content);
    FillRect(context, &content, (HBRUSH)GetStockObject(BLACK_BRUSH));
}

/// Keeps the size that the user gives the window within its limits, which are those of the whole window.
static void limitSize(const WLWindow *window, MINMAXINFO *information) {
    RECT borders = bordersOf(window);
    if (!window->hasFrame) {
        // The system's own minimum leaves room for a title bar.
        information->ptMinTrackSize = (POINT){.x = 1, .y = 1};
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

/// Resizes the content area, keeping the window's top-left corner in place.
static void applyContentSize(const WLWindow *window, WLSize size);

void WLWindowChooseMenuItem(WLWindow *window, uint16_t identifier) {
    emitEvent(window, (WLWindowEvent){.kind = WLWindowMenuItemChosen, .item = identifier});
}

void WLWindowApplyMenuBar(WLWindow *window, WLMenuBar *bar) {
    if (window->isInMenuLoop) {
        // Destroying the menu that is open would close it under the user.
        if (window->pendingMenuBar) {
            WLMenuBarFree(window->pendingMenuBar);
        }
        window->pendingMenuBar = bar;
        return;
    }
    WLSize size = contentSizeOf(window);
    bool keepsSize = !IsIconic(window->handle) && !IsZoomed(window->handle);
    HMENU previous = window->menu;
    // A window without a frame has no room for a menu bar, whose shortcuts it still has.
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
    SetMenu(window->handle, menu);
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

/// Flashes a window's title bar or its button in the taskbar, or stops, as `FlashWindowEx`'s flags say.
static void flash(HWND handle, DWORD flags) {
    FLASHWINFO information = {.cbSize = sizeof information, .hwnd = handle, .dwFlags = flags};
    FlashWindowEx(&information);
}

/// Stops the flashing of a window's request for the user's attention, if it has one.
static void stopAttention(WLWindow *window) {
    HWND button = window->attentionButton;
    if (!button) {
        return;
    }
    window->attentionButton = NULL;
    flash(window->handle, FLASHW_STOP);
    // The owner may have ended since.
    if (button != window->handle && IsWindow(button)) {
        flash(button, FLASHW_STOP);
    }
}

// Windows that follow the active one

/// Whether a window is `owner`, or is owned by it, directly or through other windows.
static bool isOwnedBy(HWND window, HWND owner) {
    for (HWND current = window; current; current = GetWindow(current, GW_OWNER)) {
        if (current == owner) {
            return true;
        }
    }
    return false;
}

/// Whether a window that windows can follow is a better owner for them than another: one that isn't minimised is
/// better than one that is, and otherwise the one activated last.
static bool leadsBetter(const WLWindow *window, const WLWindow *other) {
    bool isMinimized = IsIconic(window->handle);
    bool isOtherMinimized = IsIconic(other->handle);
    if (isMinimized != isOtherMinimized) {
        return !isMinimized;
    }
    return window->activation > other->activation;
}

/// The window that `follower` should follow among those it can, which are shown, aren't tool windows and aren't owned
/// by it: the one activated last, unless it's minimised and another isn't; or `NULL` for none.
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

/// Hides a window that follows the active one while its owner is minimised, and shows it again when it isn't, as the
/// system does with owned windows; it doesn't for a window that was given a minimised owner, or shown with one.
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

/// Gives a window that follows the active one another owner, unless that owner is owned by it, and hides or shows it
/// as its owner is minimised or not.
///
/// - Parameter raises: Whether to bring it in front, because its new owner was just activated.
static void setOwner(WLWindow *follower, HWND _Nullable owner, bool raises) {
    if (GetWindow(follower->handle, GW_OWNER) != owner && !(owner && isOwnedBy(owner, follower->handle))) {
        // `SetWindowLongPtrW` documents this index as setting a new owner for a window that isn't a child.
        SetWindowLongPtrW(follower->handle, GWLP_HWNDPARENT, (LONG_PTR)owner);
        if (raises) {
            SetWindowPos(follower->handle, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        }
    }
    matchOwner(follower);
}

/// A window was activated: its request for the user's attention ends, and the windows that follow the active one
/// follow it, unless it's a tool window.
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

/// Gives the windows that follow a window that is ending to the one they should follow next, or to none, so that the
/// system doesn't destroy them with it. The window is no longer among the thread's.
static void passFollowers(const WLWindow *window) {
    for (WLWindow *follower = WLWindows; follower; follower = follower->next) {
        if (follower->followsActiveWindow && GetWindow(follower->handle, GW_OWNER) == window->handle) {
            setOwner(follower, lastActive(follower), false);
        }
    }
}

/// A window is no longer minimised: the windows that follow it and were hidden with it are shown again, if the system
/// doesn't.
static void showFollowers(const WLWindow *window) {
    for (WLWindow *follower = WLWindows; follower; follower = follower->next) {
        if (follower->followsActiveWindow && GetWindow(follower->handle, GW_OWNER) == window->handle) {
            matchOwner(follower);
        }
    }
}

// Messages

/// Handles a message of a window.
///
/// - Returns: Whether `answer` is the answer to the message. If not, the system handles it too.
static bool receive(WLWindow *window, UINT message, WPARAM wParam, LPARAM lParam, LRESULT *answer) {
    *answer = 0;
    switch (message) {
    case WM_COMMAND:
        // A menu's command comes from no control, and its notification, the high word, is zero.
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
            // Once the menu has finished closing.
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
        // The window is closed later, if it agrees.
        emitKind(window, WLWindowCloseRequested);
        return true;
    case WM_SYSCOMMAND:
        // Alt+F4 and the taskbar close a window without a button, too. The low four bits are the system's.
        return (wParam & 0xFFF0) == SC_CLOSE && !window->canClose;
    case WM_GETMINMAXINFO:
        limitSize(window, (MINMAXINFO *)lParam);
        return true;
    case WM_WINDOWPOSCHANGING:
        // The system would leave room for a title bar. The sizes that are set are already within the limits.
        return !window->hasFrame;
    case WM_NCCALCSIZE:
        if (!window->hasFrame) {
            fillFrame(window, (RECT *)lParam);
        }
        return !window->hasFrame;
    case WM_NCACTIVATE:
        if (!window->hasFrame) {
            // The parameter keeps the system from drawing the title bar that can't be seen.
            *answer = DefWindowProcW(window->handle, message, wParam, -1);
        }
        return !window->hasFrame;
    case WM_ERASEBKGND:
        if (!window->isOpaque) {
            clearBackground(window, (HDC)wParam);
            *answer = 1;
        }
        return !window->isOpaque;
    case WM_SIZE:
        didResize(window, wParam);
        if (wParam != SIZE_MINIMIZED) {
            showFollowers(window);
        }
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
            // The window is active again: the keyboard goes back to where it was.
            HWND focus = window->overlayFocus;
            window->overlayFocus = NULL;
            SetFocus(focus);
        }
        else if (window->webView) {
            WLWebViewTakeFocus(window->webView);
        }
        return true;
    case WM_ACTIVATE:
        // The low word says whether the window is active; the high one, whether it's minimised.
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
        // The system hides a window with its owner when the owner is minimised, and shows it when it's restored.
        if (lParam == SW_PARENTCLOSING) {
            window->isHiddenWithOwner = true;
        }
        else if (lParam == SW_PARENTOPENING) {
            window->isHiddenWithOwner = false;
        }
        return false;
    case WM_DPICHANGED: {
        // The frame that the system suggests keeps the window's size in points.
        const RECT *frame = (const RECT *)lParam;
        SetWindowPos(
            window->handle,
            NULL,
            frame->left,
            frame->top,
            widthOf(frame),
            heightOf(frame),
            SWP_NOZORDER | SWP_NOACTIVATE
        );
        WLWindowPlaceOverlays(window);
        // The low word is the new scale, which the icons' sizes follow.
        applyIcons(window, LOWORD(wParam));
        return true;
    }
    default:
        return false;
    }
}

/// Handles the messages of the windows. A window may no longer exist when the system's own handling ends.
static LRESULT CALLBACK windowProcedure(HWND handle, UINT message, WPARAM wParam, LPARAM lParam) {
    WLWindow *window = (WLWindow *)GetWindowLongPtrW(handle, GWLP_USERDATA);
    LRESULT answer;
    if (window && receive(window, message, wParam, lParam, &answer)) {
        return answer;
    }
    return DefWindowProcW(handle, message, wParam, lParam);
}

// Creation

/// Win32's style for a window's options.
static DWORD styleOf(const WLWindowOptions *options) {
    bool canMaximize = options->canMaximize && options->canResize;
    // A window without a frame has a title bar for the system, which animates it and arranges it as any other; the
    // content area covers it.
    DWORD style = WS_OVERLAPPED | WS_CAPTION;
    if (options->isOpaque) {
        // Another kind of window doesn't paint over the webview.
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
        // It holds the buttons. The one to close is always among them, so without the others there are none.
        style |= WS_SYSMENU;
    }
    return style;
}

/// Win32's extended style for a window's options.
static DWORD extendedStyleOf(const WLWindowOptions *options) {
    return (options->isToolWindow ? WS_EX_TOOLWINDOW : 0) | (options->isTopmost ? WS_EX_TOPMOST : 0);
}

/// Gives a window its shadow and its transparency, and removes its frame, if it has none.
static void applyAppearance(const WLWindow *window) {
    HWND handle = window->handle;
    if (!window->isOpaque) {
        // An empty region makes the whole window show what is behind it wherever nothing is drawn, without a blur.
        HRGN region = CreateRectRgn(0, 0, -1, -1);
        DWM_BLURBEHIND blur = {.dwFlags = DWM_BB_ENABLE | DWM_BB_BLURREGION, .fEnable = TRUE, .hRgnBlur = region};
        WLCheck(DwmEnableBlurBehindWindow(handle, &blur), L"DwmEnableBlurBehindWindow");
        DeleteObject(region);
    }
    if (window->hasFrame) {
        return;
    }
    if (window->isOpaque) {
        // The system draws a shadow only around windows with some of its frame, even if it can't be seen.
        MARGINS margins = {.cyTopHeight = 1};
        WLCheck(DwmExtendFrameIntoClientArea(handle, &margins), L"DwmExtendFrameIntoClientArea");
    }
    else {
        // Only Windows 11 has rounded corners and coloured borders to turn off.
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

/// Resizes the content area, keeping the window's top-left corner in place.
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

/// What ``WLWindowCreate`` passes to the thread.
typedef struct {
    const WLWindowOptions *options;
    WLWindowHandler handler;
    void *context;
    WLWindow *window;
    HRESULT result;
} Creation;

/// Creates a window.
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
        // What Win32 calls the parent of a window that isn't a child is its owner.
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

    // From here on, the window's messages reach it.
    SetWindowLongPtrW(handle, GWLP_USERDATA, (LONG_PTR)window);
    applyAppearance(window);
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

/// Destroys Win32's window, with its menu bar, and its icons, and frees the window's memory.
static void finish(WLWindow *window) {
    DestroyWindow(window->handle);
    WLWindowFreeMenuBar(window);
    if (window->bigIcon) {
        DestroyIcon(window->bigIcon);
    }
    if (window->smallIcon) {
        DestroyIcon(window->smallIcon);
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
    // The call that shows a dialog still needs its owner.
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

/// Destroys a window.
static void destroy(void *payload) {
    WLWindowEnd(payload);
}

void WLWindowDestroy(WLWindow *window) {
    WLRun(destroy, window);
}

// What is asked of a window

/// What the functions that don't wait pass to the thread.
typedef struct {
    WLWindow *window;
    double first;
    double second;
    wchar_t *text;
} Call;

/// Leaves a call to the thread.
static void post(WLWork work, WLWindow *window, double first, double second, const wchar_t *text) {
    Call *call = WLNew(Call);
    *call = (Call){.window = window, .first = first, .second = second, .text = WLCopy(text)};
    WLPost(work, call);
}

/// Takes a call, whose memory is freed.
static Call take(void *payload) {
    Call call = *(Call *)payload;
    free(payload);
    return call;
}

/// Starts reporting changes.
static void startReporting(void *payload) {
    WLWindow *window = take(payload).window;
    window->reportedSize = contentSizeOf(window);
    window->reportedPosition = positionOf(window);
    window->isReporting = true;
}

void WLWindowStartReporting(WLWindow *window) {
    post(startReporting, window, 0, 0, NULL);
}

/// Sets the title.
static void setTitle(void *payload) {
    Call call = take(payload);
    SetWindowTextW(call.window->handle, call.text);
    free(call.text);
}

void WLWindowSetTitle(WLWindow *window, const uint16_t *title) {
    post(setTitle, window, 0, 0, title);
}

/// Sets the size of the content area.
static void setContentSize(void *payload) {
    Call call = take(payload);
    applyContentSize(call.window, (WLSize){.width = call.first, .height = call.second});
}

void WLWindowSetContentSize(WLWindow *window, WLSize size) {
    post(setContentSize, window, size.width, size.height, NULL);
}

/// Sets the position.
static void setPosition(void *payload) {
    Call call = take(payload);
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

/// Shows a window.
static void showWindow(WLWindow *window) {
    window->isShown = true;
    window->isHiddenWithOwner = false;
    ShowWindow(window->handle, SW_SHOW);
    updateVisibility(window);
}

/// Shows a window.
static void show(void *payload) {
    showWindow(take(payload).window);
}

void WLWindowShow(WLWindow *window) {
    post(show, window, 0, 0, NULL);
}

/// Shows a window in front of the others.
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

/// Hides a window.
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

/// Whether a window is on the screen or minimised: shown, and not hidden while its owner is minimised.
static bool isShownOrMinimized(const WLWindow *window) {
    return window->isShown && !window->isHiddenWithOwner;
}

/// Minimises a window that is shown and has a button to minimise it.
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

/// Maximises a window that is shown and has a button to maximise it, bringing it back first if it's minimised.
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

/// Brings back a minimised window as it was, maximised or not, or gives a maximised one its earlier size and place.
static void restore(void *payload) {
    WLWindow *window = take(payload).window;
    if (isShownOrMinimized(window) && (IsIconic(window->handle) || IsZoomed(window->handle))) {
        ShowWindow(window->handle, SW_RESTORE);
    }
}

void WLWindowRestore(WLWindow *window) {
    post(restore, window, 0, 0, NULL);
}

/// Asks for the user's attention, or stops asking.
static void requestAttention(void *payload) {
    Call call = take(payload);
    WLWindow *window = call.window;
    WLAttention attention = (WLAttention)call.first;
    stopAttention(window);
    if (attention == WLAttentionNone || GetForegroundWindow() == window->handle) {
        return;
    }
    // An owned window has no button in the taskbar: the owner at the top of its owners has the one that stands for it.
    HWND button = GetAncestor(window->handle, GA_ROOTOWNER);
    if (!button) {
        button = window->handle;
    }
    // Each window stops flashing when it comes to the foreground.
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

/// What ``WLWindowGetGeometry`` passes to the thread.
typedef struct {
    const WLWindow *window;
    WLWindowGeometry geometry;
} Question;

/// Measures a window.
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
    // It doesn't change.
    return window->handle;
}

// The mouse

/// Whether a point of the screen, in pixels, is in the content area, and not in another window in front of it.
static bool containsPoint(const WLWindow *window, POINT point) {
    // The webview's own windows are children of this one.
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

/// Whether the mouse's main button is pressed. Win32 reports the physical buttons, which the user may have swapped.
static bool isMousePressed(void) {
    return GetAsyncKeyState(GetSystemMetrics(SM_SWAPBUTTON) ? VK_RBUTTON : VK_LBUTTON) < 0;
}

/// Moves a window, or maximises or restores it. Only a real press in it counts, so a script can't do it on its own.
static void pressTitleBar(void *payload) {
    Call call = take(payload);
    HWND handle = call.window->handle;
    POINT mouse = {0};
    GetCursorPos(&mouse);
    if (!isMousePressed() || !containsPoint(call.window, mouse)) {
        return;
    }
    switch ((int)call.first) {
    case 1:
        // Presses the title bar instead. The webview, in another process, has the mouse until then.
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

// What is in front of the webview

void WLWindowRaiseFront(WLWindow *window) {
    WLWindowRaiseOverlays(window);
    if (window->edges) {
        WLEdgesUpdate(window->edges);
    }
}
