// Notification-area (system tray) status items.

#include "Internal.h"
#include <shellapi.h>
#include <shellscalingapi.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include <windowsx.h>

#pragma comment(lib, "shcore")

/// Callback message posted by `Shell_NotifyIconW` when the user interacts with the icon.
#define ICON_MESSAGE (WM_APP + 2)

/// Fixed icon identifier on the status item's hidden message window.
#define ICON_IDENTIFIER 1

/// Number of icon variants: default (0), light taskbar (1), and dark taskbar (2).
#define IMAGE_COUNT 3

/// Gap in points between a status item's popup window and the taskbar or monitor edge.
#define WINDOW_MARGIN 12

/// Owned copy of a status item icon source.
typedef struct {
    WLIconImageKind kind;
    wchar_t *path;
    uint8_t *png;
    size_t pngLength;
} Image;

struct WLStatusItem {
    /// Hidden top-level window receiving tray notifications and global `TaskbarCreated` broadcasts.
    HWND handle;
    /// Event callback.
    WLStatusItemHandler handler;
    /// Caller context passed to `handler`.
    void *context;
    /// Icon variants: default (0), light taskbar (1), and dark taskbar (2).
    Image images[IMAGE_COUNT];
    /// Currently active tray `HICON`, or `NULL` if none (owned by the status item).
    HICON icon;
    /// Index in `images` used to build `icon`, or `-1`.
    int iconImage;
    /// Monitor DPI for which `icon` was loaded.
    UINT iconDPI;
    /// Hover tooltip text (empty if none).
    wchar_t toolTip[128];
    /// Whether the icon is currently registered with `Shell_NotifyIconW`.
    bool isAdded;
    /// Active context menu handle, or `NULL` (owned by the status item).
    HMENU menu;
    /// Pending menu replacement waiting for the currently open menu to close (valid only when `hasPendingMenu` is
    /// `true`).
    HMENU pendingMenu;
    bool hasPendingMenu;
    /// Whether `TrackPopupMenuEx` is currently open.
    bool isMenuOpen;
    /// Set if destruction occurred while `TrackPopupMenuEx` was open, deferring `free(item)` until it returns.
    bool isEnding;
    /// Whether clicking the icon emits ``WLStatusItemClicked`` rather than opening the menu.
    bool takesClicks;
    /// Next item in the thread's global `WLStatusItems` list.
    struct WLStatusItem *next;
};

WLStatusItem *WLStatusItems;

/// Registered `TaskbarCreated` message broadcast to all top-level windows when Explorer starts or restarts.
static UINT taskbarCreatedMessage;

// Events

/// Dispatches an event to the status item's handler.
static void emit(WLStatusItem *item, WLStatusItemEventKind kind, uint16_t identifier) {
    WLStatusItemEvent event = {.kind = kind, .item = identifier};
    item->handler(item->context, &event);
}

// Tray icon

/// Returns `true` if Windows is configured to use a light system/taskbar theme.
static bool isTaskbarLight(void) {
    DWORD value = 0;
    DWORD size = sizeof(value);
    LSTATUS status = RegGetValueW(
        HKEY_CURRENT_USER,
        L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
        L"SystemUsesLightTheme",
        RRF_RT_REG_DWORD,
        NULL,
        &value,
        &size
    );
    // Default to dark taskbar if the registry key is absent.
    return status == ERROR_SUCCESS && value != 0;
}

/// Returns the effective DPI of the primary monitor (which hosts the notification area).
static UINT mainScreenDPI(void) {
    HMONITOR monitor = MonitorFromPoint((POINT){0, 0}, MONITOR_DEFAULTTOPRIMARY);
    UINT x = USER_DEFAULT_SCREEN_DPI;
    UINT y = USER_DEFAULT_SCREEN_DPI;
    if (FAILED(GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &x, &y))) {
        return USER_DEFAULT_SCREEN_DPI;
    }
    return x;
}

/// Selects the best available image index for the current taskbar theme, or `-1` if none is set.
static int chosenImage(const WLStatusItem *item) {
    // Preference order: theme-specific, theme-neutral, then opposite theme.
    static const int light[IMAGE_COUNT] = {1, 0, 2};
    static const int dark[IMAGE_COUNT] = {2, 0, 1};
    const int *order = isTaskbarLight() ? light : dark;
    for (int index = 0; index < IMAGE_COUNT; index++) {
        if (item->images[order[index]].kind != WLIconImageNone) {
            return order[index];
        }
    }
    return -1;
}

/// Loads or decodes an `HICON` sized for the notification area at `dpi`, writing any failure `HRESULT` to `failure`.
static HICON makeIcon(const Image *image, UINT dpi, HRESULT *failure) {
    int side = GetSystemMetricsForDpi(SM_CXSMICON, dpi);
    *failure = S_OK;
    if (image->kind == WLIconImagePNG) {
        return WLIconFromPNG(image->png, image->pngLength, side, failure);
    }
    HICON icon = LoadImageW(NULL, image->path, IMAGE_ICON, side, side, LR_LOADFROMFILE);
    if (!icon) {
        *failure = WLLastResult();
    }
    return icon;
}

/// Synchronises `item`'s icon and tooltip with the Windows notification area (adding, updating, or removing it).
static void sync(WLStatusItem *item) {
    NOTIFYICONDATAW data = {.cbSize = sizeof(NOTIFYICONDATAW), .hWnd = item->handle, .uID = ICON_IDENTIFIER};
    if (!item->icon) {
        if (item->isAdded) {
            Shell_NotifyIconW(NIM_DELETE, &data);
            item->isAdded = false;
        }
        return;
    }
    data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | (item->toolTip[0] ? NIF_SHOWTIP : 0);
    data.uCallbackMessage = ICON_MESSAGE;
    data.hIcon = item->icon;
    wcsncpy_s(data.szTip, ARRAYSIZE(data.szTip), item->toolTip, _TRUNCATE);
    if (item->isAdded) {
        if (!Shell_NotifyIconW(NIM_MODIFY, &data)) {
            WLReport(WLProblemDebug, L"The notification area didn't take the status item's new icon");
        }
        return;
    }
    // If the taskbar is absent (e.g. while Explorer restarts), `TaskbarCreated` will re-add it once available.
    if (!Shell_NotifyIconW(NIM_ADD, &data)) {
        WLReport(WLProblemDebug, L"The notification area didn't take the status item's icon");
        return;
    }
    // Enable `NOTIFYICON_VERSION_4` so keyboard selection and anchor coordinates are reported in `NIN_KEYSELECT`.
    data.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &data);
    item->isAdded = true;
}

/// Rebuilds the tray `HICON` if the chosen variant or DPI changed (or if `isForced`), keeping the existing icon if
/// loading fails.
static void refreshIcon(WLStatusItem *item, bool isForced) {
    int image = chosenImage(item);
    UINT dpi = mainScreenDPI();
    if (!isForced && image == item->iconImage && dpi == item->iconDPI) {
        return;
    }
    HICON icon = NULL;
    if (image >= 0) {
        HRESULT failure;
        icon = makeIcon(&item->images[image], dpi, &failure);
        if (!icon) {
            if (item->images[image].kind == WLIconImagePNG) {
                WLReport(WLProblemWarning, L"The status item's PNG image can't be used: 0x%08X", (unsigned)failure);
            }
            else {
                WLReport(
                    WLProblemWarning,
                    L"The status item's icon in %ls can't be read: 0x%08X",
                    item->images[image].path,
                    (unsigned)failure
                );
            }
            return;
        }
    }
    HICON previous = item->icon;
    item->icon = icon;
    item->iconImage = image;
    item->iconDPI = dpi;
    sync(item);
    // Safe to destroy the old icon now that the notification area holds the new one.
    if (previous) {
        DestroyIcon(previous);
    }
}

// Context menu

/// Replaces `item`'s menu handle and destroys the previous one.
static void applyMenu(WLStatusItem *item, HMENU menu) {
    if (item->menu) {
        DestroyMenu(item->menu);
    }
    item->menu = menu;
}

/// Queries the work area and full bounds of the monitor containing `rectangle`.
static void screenOf(const RECT *rectangle, RECT *work, RECT *screen) {
    MONITORINFO information = {.cbSize = sizeof(MONITORINFO)};
    GetMonitorInfoW(MonitorFromRect(rectangle, MONITOR_DEFAULTTONEAREST), &information);
    *work = information.rcWork;
    *screen = information.rcMonitor;
}

/// Opens the context menu at screen coordinates `point` and emits an event if an item is chosen.
static void openMenu(WLStatusItem *item, POINT point) {
    if (!item->menu || item->isMenuOpen) {
        return;
    }
    RECT anchor = {point.x, point.y, point.x + 1, point.y + 1};
    RECT work;
    RECT screen;
    screenOf(&anchor, &work, &screen);
    // Open upward when anchored in the lower half of the screen so the menu expands away from the taskbar.
    UINT flags = TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON
        | (GetSystemMetrics(SM_MENUDROPALIGNMENT) ? TPM_RIGHTALIGN : TPM_LEFTALIGN)
        | (point.y > (screen.top + screen.bottom) / 2 ? TPM_BOTTOMALIGN : TPM_TOPALIGN);
    // `SetForegroundWindow` is required so clicking outside the popup menu dismisses it.
    SetForegroundWindow(item->handle);
    item->isMenuOpen = true;
    UINT chosen = (UINT)TrackPopupMenuEx(item->menu, flags, point.x, point.y, item->handle, NULL);
    item->isMenuOpen = false;
    if (!item->isEnding) {
        // Post `WM_NULL` as documented for `TrackPopupMenuEx` so subsequent menu displays switch focus cleanly.
        PostMessageW(item->handle, WM_NULL, 0, 0);
    }
    if (item->isEnding) {
        // Item was destroyed while `TrackPopupMenuEx` was running; finish freeing remaining resources now.
        DestroyMenu(item->menu);
        free(item);
        return;
    }
    if (item->hasPendingMenu) {
        applyMenu(item, item->pendingMenu);
        item->pendingMenu = NULL;
        item->hasPendingMenu = false;
    }
    if (chosen != 0) {
        emit(item, WLStatusItemMenuItemChosen, (uint16_t)chosen);
    }
}

// Window messages

/// Dispatches a `NOTIFYICON_VERSION_4` tray interaction event (`anchor` packs the screen coordinates).
static void receiveIconEvent(WLStatusItem *item, UINT event, WPARAM anchor) {
    POINT point = {GET_X_LPARAM(anchor), GET_Y_LPARAM(anchor)};
    switch (event) {
    case NIN_SELECT:
    case NIN_KEYSELECT:
        if (item->takesClicks) {
            emit(item, WLStatusItemClicked, 0);
        }
        else {
            openMenu(item, point);
        }
        break;
    case WM_CONTEXTMENU:
        if (item->menu) {
            openMenu(item, point);
        }
        else if (item->takesClicks) {
            emit(item, WLStatusItemClicked, 0);
        }
        break;
    }
}

/// Window procedure for the status item's hidden message window.
static LRESULT CALLBACK itemProcedure(HWND handle, UINT message, WPARAM wParam, LPARAM lParam) {
    WLStatusItem *item = (WLStatusItem *)GetWindowLongPtrW(handle, GWLP_USERDATA);
    if (!item) {
        return DefWindowProcW(handle, message, wParam, lParam);
    }
    if (message == ICON_MESSAGE) {
        // Under `NOTIFYICON_VERSION_4`, `LOWORD(lParam)` is the notification event and `wParam` is the anchor point.
        receiveIconEvent(item, LOWORD(lParam), wParam);
        return 0;
    }
    if (message == taskbarCreatedMessage && taskbarCreatedMessage != 0) {
        // Explorer restarted and recreated the taskbar; re-register the icon.
        item->isAdded = false;
        refreshIcon(item, true);
        return 0;
    }
    switch (message) {
    case WM_SETTINGCHANGE:
        // Refresh icon when the Windows system/taskbar theme changes.
        if (lParam && wcscmp((const wchar_t *)lParam, L"ImmersiveColorSet") == 0) {
            refreshIcon(item, false);
        }
        break;
    case WM_DISPLAYCHANGE:
    case WM_DPICHANGED:
        refreshIcon(item, false);
        break;
    }
    return DefWindowProcW(handle, message, wParam, lParam);
}

// Creation and destruction

/// Synchronous creation request executed on the windows thread.
typedef struct {
    WLStatusItemHandler handler;
    void *context;
    WLStatusItem *item;
    HRESULT result;
} Creation;

/// Creates the status item and its hidden message window.
static void create(void *payload) {
    Creation *creation = payload;
    WLRegisterClass(L"SwiftDuet.StatusItem", NULL, itemProcedure);
    if (!taskbarCreatedMessage) {
        taskbarCreatedMessage = RegisterWindowMessageW(L"TaskbarCreated");
    }
    // `WS_EX_TOOLWINDOW` prevents a taskbar entry; the window itself is never shown.
    HWND handle = WLMakeWindow(L"SwiftDuet.StatusItem", L"", WS_POPUP, WS_EX_TOOLWINDOW, NULL);
    if (!handle) {
        creation->result = WLLastResult();
        return;
    }
    if (taskbarCreatedMessage) {
        // Allow `TaskbarCreated` even if this process runs elevated while Explorer does not (UIPI).
        ChangeWindowMessageFilterEx(handle, taskbarCreatedMessage, MSGFLT_ALLOW, NULL);
    }
    WLStatusItem *item = WLNew(WLStatusItem);
    item->handle = handle;
    item->handler = creation->handler;
    item->context = creation->context;
    item->iconImage = -1;
    item->next = WLStatusItems;
    WLStatusItems = item;
    // Attach `item` before returning so subsequent messages route to `itemProcedure`.
    SetWindowLongPtrW(handle, GWLP_USERDATA, (LONG_PTR)item);
    creation->item = item;
    creation->result = S_OK;
}

WLResult WLStatusItemCreate(WLStatusItemHandler handler, void *context, WLStatusItem **item) {
    Creation creation = {.handler = handler, .context = context, .result = E_ABORT};
    HRESULT result = WLStart();
    if (SUCCEEDED(result)) {
        WLRun(create, &creation);
        result = creation.result;
    }
    *item = creation.item;
    return result;
}

/// Frees owned icon buffers and resets `image` to ``WLIconImageNone``.
static void freeImage(Image *image) {
    free(image->path);
    free(image->png);
    *image = (Image){.kind = WLIconImageNone};
}

void WLStatusItemEnd(WLStatusItem *item) {
    SetWindowLongPtrW(item->handle, GWLP_USERDATA, 0);
    for (WLStatusItem **link = &WLStatusItems; *link; link = &(*link)->next) {
        if (*link == item) {
            *link = item->next;
            break;
        }
    }
    NOTIFYICONDATAW data = {.cbSize = sizeof(NOTIFYICONDATAW), .hWnd = item->handle, .uID = ICON_IDENTIFIER};
    if (item->isAdded) {
        Shell_NotifyIconW(NIM_DELETE, &data);
    }
    emit(item, WLStatusItemDestroyed, 0);
    if (item->icon) {
        DestroyIcon(item->icon);
    }
    for (int index = 0; index < IMAGE_COUNT; index++) {
        freeImage(&item->images[index]);
    }
    if (item->hasPendingMenu && item->pendingMenu) {
        DestroyMenu(item->pendingMenu);
    }
    if (item->isMenuOpen) {
        // `TrackPopupMenuEx` is still on the stack; end the menu and defer freeing `item` and its `HMENU` until it
        // returns.
        item->isEnding = true;
        EndMenu();
        DestroyWindow(item->handle);
        return;
    }
    if (item->menu) {
        DestroyMenu(item->menu);
    }
    DestroyWindow(item->handle);
    free(item);
}

/// Destroys a status item on the windows thread.
static void destroy(void *payload) {
    WLStatusItemEnd(payload);
}

void WLStatusItemDestroy(WLStatusItem *item) {
    WLRun(destroy, item);
}

// Updates

/// Asynchronous icon update request carrying copied image sources.
typedef struct {
    WLStatusItem *item;
    Image images[IMAGE_COUNT];
} IconCall;

/// Deep-copies a ``WLIconImage``.
static Image copyImage(const WLIconImage *image) {
    Image copy = {.kind = image->kind};
    switch (image->kind) {
    case WLIconImageICOFile:
        copy.path = WLCopy(image->path);
        break;
    case WLIconImagePNG:
        if (image->png && image->pngLength > 0) {
            copy.png = WLAllocate(image->pngLength);
            memcpy(copy.png, image->png, image->pngLength);
            copy.pngLength = image->pngLength;
        }
        break;
    case WLIconImageNone:
        break;
    }
    return copy;
}

/// Replaces `item`'s stored image variants and refreshes the tray icon.
static void setIcon(void *payload) {
    IconCall *call = payload;
    WLStatusItem *item = call->item;
    for (int index = 0; index < IMAGE_COUNT; index++) {
        freeImage(&item->images[index]);
        item->images[index] = call->images[index];
    }
    free(call);
    refreshIcon(item, true);
}

void WLStatusItemSetIcon(
    WLStatusItem *item,
    const WLIconImage *image,
    const WLIconImage *lightImage,
    const WLIconImage *darkImage
) {
    IconCall *call = WLNew(IconCall);
    call->item = item;
    call->images[0] = copyImage(image);
    call->images[1] = copyImage(lightImage);
    call->images[2] = copyImage(darkImage);
    WLPost(setIcon, call);
}

/// Generic asynchronous call payload for status item updates.
typedef struct {
    WLStatusItem *item;
    wchar_t *text;
    bool flag;
    WLWindow *window;
    HMENU menu;
} Call;

/// Heap-allocates a copy of `call` and posts `work` to the windows thread.
static void post(WLWork work, Call call) {
    Call *copy = WLNew(Call);
    *copy = call;
    WLPost(work, copy);
}

/// Unpacks and frees a heap-allocated `Call`.
static Call take(void *payload) {
    Call call = *(Call *)payload;
    free(payload);
    return call;
}

/// Updates the tooltip text.
static void setToolTip(void *payload) {
    Call call = take(payload);
    WLStatusItem *item = call.item;
    item->toolTip[0] = 0;
    if (call.text) {
        wcsncpy_s(item->toolTip, ARRAYSIZE(item->toolTip), call.text, _TRUNCATE);
        free(call.text);
    }
    if (item->icon) {
        sync(item);
    }
}

void WLStatusItemSetToolTip(WLStatusItem *item, const uint16_t *toolTip) {
    post(setToolTip, (Call){.item = item, .text = WLCopy(toolTip)});
}

/// Asynchronous menu update request carrying copied item definitions and titles.
typedef struct {
    WLStatusItem *item;
    WLMenuItem *items;
    size_t count;
} MenuCall;

/// Builds a popup menu from copied items and applies it (or defers it until the open menu closes).
static void setMenu(void *payload) {
    MenuCall *call = payload;
    WLStatusItem *item = call->item;
    HMENU menu = call->count > 0 ? WLPopupMenuCreate(call->items, call->count) : NULL;
    for (size_t index = 0; index < call->count; index++) {
        free((void *)call->items[index].title);
    }
    free(call->items);
    free(call);
    if (item->isMenuOpen) {
        if (item->hasPendingMenu && item->pendingMenu) {
            DestroyMenu(item->pendingMenu);
        }
        item->pendingMenu = menu;
        item->hasPendingMenu = true;
        return;
    }
    applyMenu(item, menu);
}

void WLStatusItemSetMenu(WLStatusItem *item, const WLMenuItem *items, size_t count) {
    MenuCall *call = WLNew(MenuCall);
    call->item = item;
    call->count = items ? count : 0;
    if (call->count > 0) {
        call->items = WLAllocate(count * sizeof(WLMenuItem));
        memcpy(call->items, items, count * sizeof(WLMenuItem));
        for (size_t index = 0; index < count; index++) {
            call->items[index].title = WLCopy(items[index].title);
        }
    }
    WLPost(setMenu, call);
}

/// Updates whether clicking the status item emits ``WLStatusItemClicked`` rather than opening the menu.
static void setTakesClicks(void *payload) {
    Call call = take(payload);
    call.item->takesClicks = call.flag;
}

void WLStatusItemSetTakesClicks(WLStatusItem *item, bool takesClicks) {
    post(setTakesClicks, (Call){.item = item, .flag = takesClicks});
}

// Window placement

/// Queries the tray icon's screen bounding rectangle in pixels, or returns `false` if unavailable.
static bool iconFrame(const WLStatusItem *item, RECT *frame) {
    NOTIFYICONIDENTIFIER identifier = {
        .cbSize = sizeof(NOTIFYICONIDENTIFIER),
        .hWnd = item->handle,
        .uID = ICON_IDENTIFIER,
    };
    return item->isAdded && SUCCEEDED(Shell_NotifyIconGetRect(&identifier, frame));
}

/// Clamps `value` to `[lowest, highest]`, returning `lowest` if `highest < lowest`.
static LONG clamp(LONG value, LONG lowest, LONG highest) {
    return value > highest ? (highest < lowest ? lowest : highest) : (value < lowest ? lowest : value);
}

/// Positions `call.window` adjacent to the tray icon (or cursor if icon bounds are unavailable).
static void placeWindow(void *payload) {
    Call call = take(payload);
    HWND handle = call.window->handle;
    RECT icon;
    if (!iconFrame(call.item, &icon)) {
        POINT pointer;
        GetCursorPos(&pointer);
        icon = (RECT){pointer.x, pointer.y, pointer.x + 1, pointer.y + 1};
    }
    RECT work;
    RECT screen;
    screenOf(&icon, &work, &screen);
    RECT frame;
    GetWindowRect(handle, &frame);
    LONG width = frame.right - frame.left;
    LONG height = frame.bottom - frame.top;
    LONG margin = MulDiv(WINDOW_MARGIN, (int)GetDpiForWindow(handle), USER_DEFAULT_SCREEN_DPI);
    LONG centreX = (icon.left + icon.right) / 2 - width / 2;
    LONG centreY = (icon.top + icon.bottom) / 2 - height / 2;
    LONG x;
    LONG y;
    if (icon.top >= work.bottom) {
        // The taskbar is at the bottom.
        x = centreX;
        y = work.bottom - height - margin;
    }
    else if (icon.bottom <= work.top) {
        x = centreX;
        y = work.top + margin;
    }
    else if (icon.right <= work.left) {
        x = work.left + margin;
        y = centreY;
    }
    else if (icon.left >= work.right) {
        x = work.right - width - margin;
        y = centreY;
    }
    else {
        // Icon sits inside the work area (for example, in the overflow flyout): place above it, or below if too close
        // to the top.
        x = centreX;
        y = icon.top - height - margin;
        if (y < work.top + margin) {
            y = icon.bottom + margin;
        }
    }
    x = clamp(x, work.left + margin, work.right - width - margin);
    y = clamp(y, work.top + margin, work.bottom - height - margin);
    SetWindowPos(handle, NULL, x, y, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
}

void WLStatusItemPlaceWindow(WLStatusItem *item, WLWindow *window) {
    post(placeWindow, (Call){.item = item, .window = window});
}

/// Synchronous query payload for ``WLStatusItemContainsPointer``.
typedef struct {
    WLStatusItem *item;
    bool answer;
} PointerQuestion;

/// Checks on the windows thread whether the cursor is over the tray icon.
static void containsPointer(void *payload) {
    PointerQuestion *question = payload;
    RECT icon;
    POINT pointer;
    question->answer = iconFrame(question->item, &icon) && GetCursorPos(&pointer) && PtInRect(&icon, pointer);
}

bool WLStatusItemContainsPointer(WLStatusItem *item) {
    PointerQuestion question = {.item = item};
    WLRun(containsPointer, &question);
    return question.answer;
}
