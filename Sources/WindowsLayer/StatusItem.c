// The status items: icons of the application's in the notification area of the taskbar.

#include "Internal.h"
#include <shellapi.h>
#include <shellscalingapi.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include <windowsx.h>

#pragma comment(lib, "shcore")

/// The message with which the notification area tells an item's window what the user did with its icon.
#define ICON_MESSAGE (WM_APP + 2)

/// The identifier of an item's icon, which is the only one of its window's.
#define ICON_IDENTIFIER 1

/// The number of an item's images: for a taskbar of either colour, a light one and a dark one.
#define IMAGE_COUNT 3

/// The space between a window placed beside an icon and the taskbar or the screen's edge, in points.
#define WINDOW_MARGIN 12

/// A copy of an image of an icon.
typedef struct {
    WLIconImageKind kind;
    wchar_t *path;
    uint8_t *png;
    size_t pngLength;
} Image;

struct WLStatusItem {
    /// The hidden window to which the notification area sends what happens to the icon. It's a top-level window, so
    /// that it receives the messages sent to all of them, such as the one that says that the taskbar was created.
    HWND handle;
    /// Receives the events.
    WLStatusItemHandler handler;
    /// Goes with the events.
    void *context;
    /// The images: for a taskbar of either colour, a light one and a dark one.
    Image images[IMAGE_COUNT];
    /// The icon in the notification area, or `NULL` if the item has none. The item destroys it.
    HICON icon;
    /// The image that the icon was made from, as an index of `images`, or -1.
    int iconImage;
    /// The scale that the icon was made for.
    UINT iconDPI;
    /// The tool tip, which is empty if there's none.
    wchar_t toolTip[128];
    /// Whether the notification area has the icon.
    bool isAdded;
    /// The menu, or `NULL` if the item has none. The item destroys it.
    HMENU menu;
    /// The menu that waits for the open one to close, and whether there's one: it may be `NULL`, for none.
    HMENU pendingMenu;
    bool hasPendingMenu;
    /// Whether the menu is open.
    bool isMenuOpen;
    /// Whether the item ended while its menu was open, and must be freed when the menu closes.
    bool isEnding;
    /// Whether a click shows a window.
    bool hasWindow;
    /// The next of the thread's status items.
    struct WLStatusItem *next;
};

WLStatusItem *WLStatusItems;

/// The message that the taskbar sends to every top-level window when it's created, as when Explorer restarts.
static UINT taskbarCreatedMessage;

// Events

/// Passes an event to the item's handler.
static void emit(WLStatusItem *item, WLStatusItemEventKind kind, uint16_t identifier) {
    WLStatusItemEvent event = {.kind = kind, .item = identifier};
    item->handler(item->context, &event);
}

// The icon

/// Whether the taskbar is light: the user chose a light colour for the system, not only for the applications.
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
    // Without the value, the taskbar is dark, as it is by default.
    return status == ERROR_SUCCESS && value != 0;
}

/// The scale of the main screen, whose taskbar holds the notification area.
static UINT mainScreenDPI(void) {
    HMONITOR monitor = MonitorFromPoint((POINT){0, 0}, MONITOR_DEFAULTTOPRIMARY);
    UINT x = USER_DEFAULT_SCREEN_DPI;
    UINT y = USER_DEFAULT_SCREEN_DPI;
    if (FAILED(GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &x, &y))) {
        return USER_DEFAULT_SCREEN_DPI;
    }
    return x;
}

/// The image for the taskbar's colour, as an index of the item's images, or -1 if it has none.
static int chosenImage(const WLStatusItem *item) {
    // The taskbar's own, the one for either colour, and the other's.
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

/// Makes the icon of an image, in the size of the notification area's icons on a screen of the given scale, or `NULL`
/// if it can't, with the reason in `failure`.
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

/// Gives the notification area the item's icon and tool tip, adding the icon if it doesn't have it, or removes the
/// icon if the item has none.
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
    // Without the taskbar, as while Explorer restarts, the icon is added when the taskbar is created.
    if (!Shell_NotifyIconW(NIM_ADD, &data)) {
        WLReport(WLProblemDebug, L"The notification area didn't take the status item's icon");
        return;
    }
    // The version in which the notification area says what the keyboard did, and where.
    data.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &data);
    item->isAdded = true;
}

/// Makes the item's icon again from the image for the taskbar's colour, if that image or the scale changed, or always
/// if `isForced`, and gives it to the notification area. An image that can't be used leaves the icon as it was.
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
    // The notification area no longer shows it.
    if (previous) {
        DestroyIcon(previous);
    }
}

// The menu

/// Gives the item a menu, which it takes, and destroys the one it had.
static void applyMenu(WLStatusItem *item, HMENU menu) {
    if (item->menu) {
        DestroyMenu(item->menu);
    }
    item->menu = menu;
}

/// The screen's area that the taskbar leaves, and the whole screen, of the screen of a rectangle.
static void screenOf(const RECT *rectangle, RECT *work, RECT *screen) {
    MONITORINFO information = {.cbSize = sizeof(MONITORINFO)};
    GetMonitorInfoW(MonitorFromRect(rectangle, MONITOR_DEFAULTTONEAREST), &information);
    *work = information.rcWork;
    *screen = information.rcMonitor;
}

/// Opens the menu at a point of the screen, in pixels, and tells the handler which item the user chose, if any.
static void openMenu(WLStatusItem *item, POINT point) {
    if (!item->menu || item->isMenuOpen) {
        return;
    }
    RECT anchor = {point.x, point.y, point.x + 1, point.y + 1};
    RECT work;
    RECT screen;
    screenOf(&anchor, &work, &screen);
    // Away from the taskbar: up from a point in the screen's lower half.
    UINT flags = TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON
        | (GetSystemMetrics(SM_MENUDROPALIGNMENT) ? TPM_RIGHTALIGN : TPM_LEFTALIGN)
        | (point.y > (screen.top + screen.bottom) / 2 ? TPM_BOTTOMALIGN : TPM_TOPALIGN);
    // The menu closes when the user clicks elsewhere only if its window is in the foreground.
    SetForegroundWindow(item->handle);
    item->isMenuOpen = true;
    UINT chosen = (UINT)TrackPopupMenuEx(item->menu, flags, point.x, point.y, item->handle, NULL);
    item->isMenuOpen = false;
    if (!item->isEnding) {
        // The menu's window needs a message after the menu, as the documentation of TrackPopupMenu says, so that the
        // next click elsewhere closes it the next time.
        PostMessageW(item->handle, WM_NULL, 0, 0);
    }
    if (item->isEnding) {
        // The item ended while the menu was open, and only its menu and its memory are left.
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

// Messages

/// The user did something with the icon: `event` says what, and `anchor` where, in pixels of the screen.
static void receiveIconEvent(WLStatusItem *item, UINT event, WPARAM anchor) {
    POINT point = {GET_X_LPARAM(anchor), GET_Y_LPARAM(anchor)};
    switch (event) {
    case NIN_SELECT:
    case NIN_KEYSELECT:
        if (item->hasWindow) {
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
        else if (item->hasWindow) {
            emit(item, WLStatusItemClicked, 0);
        }
        break;
    }
}

/// Handles the messages of a status item's window.
static LRESULT CALLBACK itemProcedure(HWND handle, UINT message, WPARAM wParam, LPARAM lParam) {
    WLStatusItem *item = (WLStatusItem *)GetWindowLongPtrW(handle, GWLP_USERDATA);
    if (!item) {
        return DefWindowProcW(handle, message, wParam, lParam);
    }
    if (message == ICON_MESSAGE) {
        // With version 4, the low word of the second parameter is what happened, and the first is where.
        receiveIconEvent(item, LOWORD(lParam), wParam);
        return 0;
    }
    if (message == taskbarCreatedMessage && taskbarCreatedMessage != 0) {
        // The new taskbar has none of the icons of the one before.
        item->isAdded = false;
        refreshIcon(item, true);
        return 0;
    }
    switch (message) {
    case WM_SETTINGCHANGE:
        // The colour of the system, and so of the taskbar, changed.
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

/// What ``WLStatusItemCreate`` passes to the thread.
typedef struct {
    WLStatusItemHandler handler;
    void *context;
    WLStatusItem *item;
    HRESULT result;
} Creation;

/// Creates a status item.
static void create(void *payload) {
    Creation *creation = payload;
    WLRegisterClass(L"SwiftDuet.StatusItem", NULL, itemProcedure);
    if (!taskbarCreatedMessage) {
        taskbarCreatedMessage = RegisterWindowMessageW(L"TaskbarCreated");
    }
    // A tool window has no button in the taskbar, and this one is never shown.
    HWND handle = WLMakeWindow(L"SwiftDuet.StatusItem", L"", WS_POPUP, WS_EX_TOOLWINDOW, NULL);
    if (!handle) {
        creation->result = WLLastResult();
        return;
    }
    if (taskbarCreatedMessage) {
        // An application with more rights than Explorer receives the taskbar's message only if it lets it through.
        ChangeWindowMessageFilterEx(handle, taskbarCreatedMessage, MSGFLT_ALLOW, NULL);
    }
    WLStatusItem *item = WLNew(WLStatusItem);
    item->handle = handle;
    item->handler = creation->handler;
    item->context = creation->context;
    item->iconImage = -1;
    item->next = WLStatusItems;
    WLStatusItems = item;
    // From here on, the window's messages reach the item.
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

/// Frees the copy of an image.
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
        // The menu closes, and the call that opened it frees the item, which it still uses, when it returns.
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

/// Destroys a status item.
static void destroy(void *payload) {
    WLStatusItemEnd(payload);
}

void WLStatusItemDestroy(WLStatusItem *item) {
    WLRun(destroy, item);
}

// Changes

/// What ``WLStatusItemSetIcon`` passes to the thread: copies of the images.
typedef struct {
    WLStatusItem *item;
    Image images[IMAGE_COUNT];
} IconCall;

/// Copies an image.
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

/// Gives an item its images, and makes its icon again.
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

/// What the other functions pass to the thread.
typedef struct {
    WLStatusItem *item;
    wchar_t *text;
    bool flag;
    WLWindow *window;
    HMENU menu;
} Call;

/// Leaves a call to the thread.
static void post(WLWork work, Call call) {
    Call *copy = WLNew(Call);
    *copy = call;
    WLPost(work, copy);
}

/// Takes a call, whose memory is freed.
static Call take(void *payload) {
    Call call = *(Call *)payload;
    free(payload);
    return call;
}

/// Sets the tool tip.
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

/// What ``WLStatusItemSetMenu`` passes to the thread: copies of the items and their titles.
typedef struct {
    WLStatusItem *item;
    WLMenuItem *items;
    size_t count;
} MenuCall;

/// Makes a menu and gives it to the item, or keeps it until the open one closes.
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

/// Sets whether a click shows a window.
static void setHasWindow(void *payload) {
    Call call = take(payload);
    call.item->hasWindow = call.flag;
}

void WLStatusItemSetHasWindow(WLStatusItem *item, bool hasWindow) {
    post(setHasWindow, (Call){.item = item, .flag = hasWindow});
}

// Placing a window

/// Answers where the icon is, in pixels of the screen, or `false` if the system doesn't say.
static bool iconFrame(const WLStatusItem *item, RECT *frame) {
    NOTIFYICONIDENTIFIER identifier = {
        .cbSize = sizeof(NOTIFYICONIDENTIFIER),
        .hWnd = item->handle,
        .uID = ICON_IDENTIFIER,
    };
    return item->isAdded && SUCCEEDED(Shell_NotifyIconGetRect(&identifier, frame));
}

/// Keeps a coordinate between two others, preferring the lower one if there's no room.
static LONG clamp(LONG value, LONG lowest, LONG highest) {
    return value > highest ? (highest < lowest ? lowest : highest) : (value < lowest ? lowest : value);
}

/// Moves a window beside the icon.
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
        // The icon is in the area that the taskbar leaves, as in the window of the icons that don't fit in it: above
        // the icon, or below it if there's no room.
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

/// What ``WLStatusItemContainsPointer`` asks the thread.
typedef struct {
    WLStatusItem *item;
    bool answer;
} PointerQuestion;

/// Answers whether the pointer is over the icon.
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
