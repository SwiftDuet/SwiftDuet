// Dark mode for the menus, which Windows offers only through undocumented functions and messages.
//
// Win32's menus are light, even in dark mode, unless the process asks `uxtheme.dll` for dark ones. That covers the
// menus that open; a window draws its own menu bar, when the system asks it to with messages that `winuser.h` doesn't
// have. Everything here is compiled only with the `WindowsUndocumentedAPIs` trait; without it, the menus stay light.

#include "Internal.h"
#include <uxtheme.h>

#pragma comment(lib, "uxtheme")

#if WindowsUndocumentedAPIs

/// `WM_UAHDRAWMENU`: draw the background of the menu bar; `lParam` is a ``BarDrawing``.
#define DRAW_BAR 0x0091
/// `WM_UAHDRAWMENUITEM`: draw an item of the menu bar; `lParam` is an ``ItemDrawing``.
#define DRAW_ITEM 0x0092

/// Background of the menu bar, that of the title bar in dark mode.
#define BAR_COLOR RGB(0x20, 0x20, 0x20)
/// Background of the item under the pointer or with its menu open.
#define SELECTED_COLOR RGB(0x3D, 0x3D, 0x3D)
/// Text of an item.
#define TEXT_COLOR RGB(0xFF, 0xFF, 0xFF)
/// Text of the items of a window that isn't active.
#define INACTIVE_TEXT_COLOR RGB(0x9B, 0x9B, 0x9B)
/// Text of a disabled item.
#define DISABLED_TEXT_COLOR RGB(0x6D, 0x6D, 0x6D)

/// What the system passes with `DRAW_BAR`.
typedef struct {
    HMENU menu;
    HDC context;
    DWORD flags;
} BarDrawing;

/// The beginning of what the system passes with `DRAW_ITEM`; the item's measures follow, and aren't needed.
typedef struct {
    DRAWITEMSTRUCT item;
    BarDrawing bar;
    int position;
} ItemDrawing;

/// `uxtheme.dll`'s `SetPreferredAppMode`, or `AllowDarkModeForApp` in Windows 10 version 1809: `1` means the same.
typedef int(WINAPI *AllowDarkMode)(int mode);
/// `uxtheme.dll`'s `RefreshImmersiveColorPolicyState` and `FlushMenuThemes`.
typedef void(WINAPI *Refresh)(void);

static AllowDarkMode allowDarkMode;
static Refresh refreshColors;
static Refresh flushMenuThemes;

/// Returns whether this is Windows 10 version 1809 or later: before it, the numbers belong to other functions of
/// `uxtheme.dll`, and calling them could stop the process.
static bool hasDarkMenus(void) {
    // `GetVersionExW` answers according to the application's manifest.
    HMODULE library = GetModuleHandleW(L"ntdll.dll");
    LONG(WINAPI * getVersion)(OSVERSIONINFOW *) = library ? (void *)GetProcAddress(library, "RtlGetVersion") : NULL;
    OSVERSIONINFOW version = {.dwOSVersionInfoSize = sizeof(OSVERSIONINFOW)};
    return getVersion && getVersion(&version) >= 0 && version.dwMajorVersion >= 10 && version.dwBuildNumber >= 17763;
}

void WLDarkMenusStart(void) {
    if (!hasDarkMenus()) {
        return;
    }
    HMODULE library = LoadLibraryExW(L"uxtheme.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!library) {
        return;
    }
    // These functions have no names, only numbers.
    allowDarkMode = (AllowDarkMode)(void *)GetProcAddress(library, MAKEINTRESOURCEA(135));
    refreshColors = (Refresh)(void *)GetProcAddress(library, MAKEINTRESOURCEA(104));
    flushMenuThemes = (Refresh)(void *)GetProcAddress(library, MAKEINTRESOURCEA(136));
    if (allowDarkMode) {
        allowDarkMode(1);
    }
    WLDarkMenusThemeChanged();
    // For the thread, which lasts as long as the process.
    WLCheck(BufferedPaintInit(), L"BufferedPaintInit");
}

void WLDarkMenusThemeChanged(void) {
    if (!allowDarkMode) {
        return;
    }
    if (refreshColors) {
        refreshColors();
    }
    if (flushMenuThemes) {
        flushMenuThemes();
    }
}

/// Returns whether `window` shows a menu bar that must be dark: in dark mode, unless the user has a high contrast
/// theme, whose colours the system draws.
static bool isBarDark(const WLWindow *window) {
    if (!allowDarkMode || !window->hasFrame || !window->menu || window->isFullScreen || !WLIsAppThemeDark()) {
        return false;
    }
    HIGHCONTRASTW contrast = {.cbSize = sizeof(HIGHCONTRASTW)};
    return !SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast, 0)
        || !(contrast.dwFlags & HCF_HIGHCONTRASTON);
}

/// Fills `area` with `color`.
static void fill(HDC context, const RECT *area, COLORREF color) {
    SetDCBrushColor(context, color);
    FillRect(context, area, (HBRUSH)GetStockObject(DC_BRUSH));
}

/// Starts drawing `area` of `window`'s menu bar, filled with `color`, to be shown by `endDrawing`.
///
/// GDI doesn't write opacity, which counts in windows that DWM blends with what's behind them. Drawn in a buffer, the
/// bar can be opaque in transparent windows. In those with a backdrop it stays as it is, which adds its colours to the
/// material's.
///
/// - Returns: The buffer, or `NULL` if it can't be made.
static HPAINTBUFFER beginDrawing(HDC target, const RECT *area, COLORREF color, HDC *context) {
    HPAINTBUFFER buffer = BeginBufferedPaint(target, area, BPBF_TOPDOWNDIB, NULL, context);
    if (buffer) {
        fill(*context, area, color);
    }
    return buffer;
}

/// Shows what was drawn in `buffer`.
static void endDrawing(const WLWindow *window, HPAINTBUFFER buffer) {
    if (!window->hasBackdrop) {
        BufferedPaintSetAlpha(buffer, NULL, 255);
    }
    EndBufferedPaint(buffer, TRUE);
}

/// The background of `window`'s menu bar: black, which adds nothing to the material, in a window with a backdrop.
static COLORREF barColorOf(const WLWindow *window) {
    return window->hasBackdrop ? RGB(0, 0, 0) : BAR_COLOR;
}

/// Draws `area` of `window`'s menu bar without anything on it.
static void drawEmpty(const WLWindow *window, HDC target, const RECT *area) {
    HDC context;
    HPAINTBUFFER buffer = beginDrawing(target, area, barColorOf(window), &context);
    if (buffer) {
        endDrawing(window, buffer);
    }
}

/// Draws the background of `window`'s menu bar.
static void drawBar(const WLWindow *window, const BarDrawing *drawing) {
    MENUBARINFO bar = {.cbSize = sizeof(MENUBARINFO)};
    RECT frame;
    if (!GetMenuBarInfo(window->handle, OBJID_MENU, 0, &bar) || !GetWindowRect(window->handle, &frame)) {
        return;
    }
    // The context's origin is the frame's corner.
    OffsetRect(&bar.rcBar, -frame.left, -frame.top);
    drawEmpty(window, drawing->context, &bar.rcBar);
}

/// Draws an item of `window`'s menu bar.
static void drawItem(const WLWindow *window, const ItemDrawing *drawing) {
    wchar_t text[256] = {0};
    MENUITEMINFOW info = {
        .cbSize = sizeof(MENUITEMINFOW),
        .fMask = MIIM_STRING,
        .dwTypeData = text,
        .cch = ARRAYSIZE(text),
    };
    if (!GetMenuItemInfoW(drawing->bar.menu, (UINT)drawing->position, TRUE, &info)) {
        return;
    }
    UINT state = drawing->item.itemState;
    COLORREF color = TEXT_COLOR;
    if (state & (ODS_GRAYED | ODS_DISABLED)) {
        color = DISABLED_TEXT_COLOR;
    }
    else if (state & ODS_INACTIVE) {
        color = INACTIVE_TEXT_COLOR;
    }
    COLORREF background = barColorOf(window);
    if (state & (ODS_HOTLIGHT | ODS_SELECTED)) {
        background = window->hasBackdrop ? SELECTED_COLOR - BAR_COLOR : SELECTED_COLOR;
    }
    RECT area = drawing->item.rcItem;
    HDC context;
    HPAINTBUFFER buffer = beginDrawing(drawing->bar.context, &area, background, &context);
    if (!buffer) {
        return;
    }
    // The buffer's context starts with the default font.
    HGDIOBJ font = SelectObject(context, GetCurrentObject(drawing->bar.context, OBJ_FONT));
    SetBkMode(context, TRANSPARENT);
    SetTextColor(context, color);
    UINT format = DT_CENTER | DT_VCENTER | DT_SINGLELINE | (state & ODS_NOACCEL ? DT_HIDEPREFIX : 0);
    DrawTextW(context, text, -1, &area, format);
    SelectObject(context, font);
    endDrawing(window, buffer);
}

/// Covers the light line that the system draws between the menu bar and the content area.
static void coverLine(const WLWindow *window) {
    RECT frame;
    RECT content;
    if (IsIconic(window->handle) || !GetWindowRect(window->handle, &frame)
        || !GetClientRect(window->handle, &content)) {
        return;
    }
    MapWindowPoints(window->handle, NULL, (POINT *)&content, 2);
    OffsetRect(&content, -frame.left, -frame.top);
    RECT line = {content.left, content.top - 1, content.right, content.top};
    HDC context = GetWindowDC(window->handle);
    if (context) {
        drawEmpty(window, context, &line);
        ReleaseDC(window->handle, context);
    }
}

bool WLDarkMenuBarReceive(const WLWindow *window, UINT message, WPARAM wParam, LPARAM lParam, LRESULT *answer) {
    switch (message) {
    case DRAW_BAR:
    case DRAW_ITEM:
        if (!isBarDark(window)) {
            return false;
        }
        if (message == DRAW_BAR) {
            drawBar(window, (const BarDrawing *)lParam);
        }
        else {
            drawItem(window, (const ItemDrawing *)lParam);
        }
        *answer = 0;
        return true;
    case WM_NCPAINT:
    case WM_NCACTIVATE:
        if (!isBarDark(window)) {
            return false;
        }
        // The system draws the frame, with the line, and then the line is covered.
        *answer = DefWindowProcW(window->handle, message, wParam, lParam);
        coverLine(window);
        return true;
    default:
        return false;
    }
}

#else

void WLDarkMenusStart(void) {
}

void WLDarkMenusThemeChanged(void) {
}

bool WLDarkMenuBarReceive(const WLWindow *window, UINT message, WPARAM wParam, LPARAM lParam, LRESULT *answer) {
    (void)window;
    (void)message;
    (void)wParam;
    (void)lParam;
    (void)answer;
    return false;
}

#endif
