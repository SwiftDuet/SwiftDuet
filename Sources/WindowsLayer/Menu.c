// Window menu bars, popup menus, and keyboard shortcut dispatch.

#include "Internal.h"
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include <wctype.h>

// Formatting menu labels

/// Returns `true` if `virtualKey` is an extended key whose scan code requires the extended-key bit for `GetKeyNameTextW`.
static bool isExtendedKey(UINT virtualKey) {
    switch (virtualKey) {
    case VK_INSERT:
    case VK_DELETE:
    case VK_HOME:
    case VK_END:
    case VK_PRIOR:
    case VK_NEXT:
    case VK_LEFT:
    case VK_RIGHT:
    case VK_UP:
    case VK_DOWN:
        return true;
    default:
        return false;
    }
}

/// Appends the localised key name (such as `"Ctrl"` or `"Del"`) for `virtualKey` to `text`.
static void appendKeyName(wchar_t *text, size_t capacity, UINT virtualKey) {
    LONG parameter = (LONG)(MapVirtualKeyW(virtualKey, MAPVK_VK_TO_VSC) << 16);
    if (isExtendedKey(virtualKey)) {
        parameter |= 1 << 24;
    }
    wchar_t name[64] = {0};
    if (GetKeyNameTextW(parameter, name, ARRAYSIZE(name)) > 0) {
        wcscat_s(text, capacity, name);
    }
}

/// Appends a tab-separated shortcut label (such as `"\tCtrl+Shift+S"`) for right-aligned display in a menu item.
static void appendShortcut(wchar_t *text, size_t capacity, const WLShortcut *shortcut) {
    wcscat_s(text, capacity, L"\t");
    if (shortcut->control) {
        appendKeyName(text, capacity, VK_CONTROL);
        wcscat_s(text, capacity, L"+");
    }
    if (shortcut->shift) {
        appendKeyName(text, capacity, VK_SHIFT);
        wcscat_s(text, capacity, L"+");
    }
    if (shortcut->alt) {
        appendKeyName(text, capacity, VK_MENU);
        wcscat_s(text, capacity, L"+");
    }
    if (shortcut->virtualKey) {
        appendKeyName(text, capacity, shortcut->virtualKey);
    }
    else {
        wchar_t key[2] = {(wchar_t)towupper(shortcut->character), 0};
        wcscat_s(text, capacity, key);
    }
}

/// Builds a heap-allocated menu item string combining its title and optional shortcut label (caller must `free`).
static wchar_t *textOf(const WLMenuItem *item) {
    const wchar_t *title = item->title ? item->title : L"";
    size_t capacity = wcslen(title) + 128;
    wchar_t *text = WLAllocate(capacity * sizeof(wchar_t));
    wcscpy_s(text, capacity, title);
    if (item->hasShortcut) {
        appendShortcut(text, capacity, &item->shortcut);
    }
    return text;
}

/// Returns the lowercase mnemonic character after a single `&` in `title`, or `0` if none exists.
static wchar_t mnemonicOf(const wchar_t *title) {
    for (const wchar_t *character = title; character && *character; character++) {
        if (*character != L'&') {
            continue;
        }
        character++;
        if (*character != L'&') {
            return (wchar_t)towlower(*character);
        }
    }
    return 0;
}

// Menu construction

/// State tracked while building an `HMENU` hierarchy from a flattened ``WLMenuItem`` array.
typedef struct {
    const WLMenuItem *items;
    size_t count;
    /// Index of the next item to consume.
    size_t next;
    WLMenuBar *bar;
} Builder;

bool WLShortcutResolve(const WLShortcut *shortcut, WLMenuShortcut *entry) {
    *entry = (WLMenuShortcut){
        .virtualKey = shortcut->virtualKey,
        .control = shortcut->control,
        .shift = shortcut->shift,
        .alt = shortcut->alt,
    };
    if (!shortcut->virtualKey) {
        // Low byte is the virtual-key code; high byte holds required modifier flags (Shift, Ctrl, Alt).
        SHORT key = VkKeyScanW(shortcut->character);
        if (key == -1 || (HIBYTE(key) & 6)) {
            return false;
        }
        entry->virtualKey = LOBYTE(key);
        entry->shift = entry->shift || (HIBYTE(key) & 1);
    }
    return true;
}

/// Resolves `item`'s shortcut against the active keyboard layout and records it in `builder->bar`.
static void addShortcut(Builder *builder, const WLMenuItem *item) {
    WLMenuShortcut entry;
    if (!WLShortcutResolve(&item->shortcut, &entry)) {
        WLReport(
            WLProblemWarning,
            L"No key of the keyboard types '%lc' without Ctrl and Alt: the shortcut of the menu item %u won't work",
            item->shortcut.character,
            (unsigned)item->identifier
        );
        return;
    }
    entry.identifier = item->identifier;
    builder->bar->shortcuts[builder->bar->shortcutCount++] = entry;
}

/// Populates `menu` with up to `count` items from `builder`, recursively creating any submenus.
static void addItems(Builder *builder, HMENU menu, size_t count, bool isMenuBar) {
    for (size_t added = 0; added < count && builder->next < builder->count; added++) {
        const WLMenuItem *item = &builder->items[builder->next];
        builder->next += 1;
        MENUITEMINFOW info = {.cbSize = sizeof(MENUITEMINFOW)};
        UINT position = (UINT)GetMenuItemCount(menu);
        if (item->kind == WLMenuItemSeparator) {
            info.fMask = MIIM_FTYPE;
            info.fType = MFT_SEPARATOR;
            InsertMenuItemW(menu, position, TRUE, &info);
            continue;
        }
        wchar_t *text = textOf(item);
        info.fMask = MIIM_STRING | MIIM_ID | MIIM_STATE;
        info.dwTypeData = text;
        info.wID = item->identifier;
        info.fState = (item->isEnabled ? MFS_ENABLED : MFS_DISABLED) | (item->isChecked ? MFS_CHECKED : 0);
        if (item->kind == WLMenuItemSubmenu) {
            HMENU submenu = CreatePopupMenu();
            addItems(builder, submenu, item->count, false);
            info.fMask |= MIIM_SUBMENU;
            info.hSubMenu = submenu;
            wchar_t mnemonic = isMenuBar ? mnemonicOf(item->title) : 0;
            if (mnemonic) {
                size_t length = wcslen(builder->bar->mnemonics);
                builder->bar->mnemonics[length] = mnemonic;
                builder->bar->mnemonics[length + 1] = 0;
            }
        }
        else if (item->hasShortcut && item->interceptsShortcut && item->isEnabled) {
            addShortcut(builder, item);
        }
        InsertMenuItemW(menu, position, TRUE, &info);
        free(text);
    }
}

/// Builds either a top-level menu bar (`isMenuBar == true`) or a popup menu from `items`.
static WLMenuBar *build(const WLMenuItem *items, size_t count, bool isMenuBar) {
    WLMenuBar *bar = WLNew(WLMenuBar);
    // Reserve one slot per item as an upper bound on intercepted shortcuts.
    bar->shortcuts = WLAllocate((count + 1) * sizeof(WLMenuShortcut));
    bar->mnemonics = WLAllocate((count + 1) * sizeof(wchar_t));
    if (count == 0) {
        return bar;
    }
    bar->menu = isMenuBar ? CreateMenu() : CreatePopupMenu();
    Builder builder = {.items = items, .count = count, .bar = bar};
    addItems(&builder, bar->menu, count, isMenuBar);
    return bar;
}

WLMenuBar *WLMenuBarCreate(const WLMenuItem *items, size_t count) {
    return build(items, count, true);
}

HMENU WLPopupMenuCreate(const WLMenuItem *items, size_t count) {
    WLMenuBar *bar = build(items, count, false);
    // Only the `HMENU` is needed; standalone popup menus do not intercept global shortcuts while closed.
    HMENU menu = bar->menu;
    bar->menu = NULL;
    WLMenuBarFree(bar);
    return menu;
}

void WLMenuBarFree(WLMenuBar *bar) {
    if (bar->menu) {
        // Recursively destroys attached submenus as well.
        DestroyMenu(bar->menu);
    }
    free(bar->shortcuts);
    free(bar->mnemonics);
    free(bar);
}

WLMenuItem *WLMenuItemsCopy(const WLMenuItem *items, size_t count) {
    if (count == 0) {
        return NULL;
    }
    WLMenuItem *copies = WLAllocate(count * sizeof(WLMenuItem));
    memcpy(copies, items, count * sizeof(WLMenuItem));
    for (size_t index = 0; index < count; index++) {
        copies[index].title = WLCopy(items[index].title);
    }
    return copies;
}

void WLMenuItemsFree(WLMenuItem *items, size_t count) {
    for (size_t index = 0; index < count; index++) {
        free((void *)items[index].title);
    }
    free(items);
}

/// Asynchronous request posted to the windows thread to replace a window's menu bar.
typedef struct {
    WLWindow *window;
    WLMenuItem *items;
    size_t count;
} MenuBarCall;

/// Builds the menu bar from copied items and applies it to the target window.
static void setMenuBar(void *payload) {
    MenuBarCall *call = payload;
    WLMenuBar *bar = WLMenuBarCreate(call->items, call->count);
    WLWindow *window = call->window;
    WLMenuItemsFree(call->items, call->count);
    free(call);
    WLWindowApplyMenuBar(window, bar);
}

void WLWindowSetMenuBar(WLWindow *window, const WLMenuItem *items, size_t count) {
    MenuBarCall *call = WLNew(MenuBarCall);
    call->window = window;
    call->count = items ? count : 0;
    call->items = WLMenuItemsCopy(items, call->count);
    WLPost(setMenuBar, call);
}

// Keyboard shortcuts and menu activation

/// Returns `true` if `virtualKey` is currently held according to thread message state.
static bool isHeld(int virtualKey) {
    return GetKeyState(virtualKey) < 0;
}

/// Opens `window`'s menu bar at `mnemonic` (or highlights the first menu when `mnemonic` is `0`).
static void openMenuBar(WLWindow *window, wchar_t mnemonic) {
    PostMessageW(window->handle, WM_SYSCOMMAND, SC_KEYMENU, (LPARAM)mnemonic);
}

/// Returns the one of `shortcuts` that `virtualKey` and the modifiers held now press, or `NULL`.
static const WLMenuShortcut *pressedShortcut(const WLMenuShortcut *shortcuts, size_t count, UINT virtualKey) {
    bool control = isHeld(VK_CONTROL);
    bool shift = isHeld(VK_SHIFT);
    bool alt = isHeld(VK_MENU);
    for (size_t index = 0; index < count; index++) {
        const WLMenuShortcut *shortcut = &shortcuts[index];
        if (shortcut->virtualKey == virtualKey && shortcut->control == control && shortcut->shift == shift
            && shortcut->alt == alt) {
            return shortcut;
        }
    }
    return NULL;
}

/// Checks if `virtualKey` + current modifiers matches an intercepted shortcut of `window`'s menu bar, or else one of
/// its hotkeys, and activates it.
static bool chooseShortcut(WLWindow *window, UINT virtualKey) {
    const WLMenuShortcut *shortcut = pressedShortcut(window->shortcuts, window->shortcutCount, virtualKey);
    if (shortcut) {
        WLWindowChooseMenuItem(window, shortcut->identifier);
        return true;
    }
    const WLMenuShortcut *hotkey = pressedShortcut(window->hotkeys, window->hotkeyCount, virtualKey);
    if (hotkey) {
        WLWindowPressHotkey(window, hotkey->identifier);
        return true;
    }
    return false;
}

bool WLWindowHandleKey(WLWindow *window, UINT virtualKey, bool isDown, bool isSystemKey, bool isInWebView) {
    if (isDown && virtualKey != VK_MENU) {
        window->isAltAlone = false;
    }
    if (isDown && chooseShortcut(window, virtualKey)) {
        return true;
    }
    // Native Win32 windows open the menu bar via normal `WM_SYSCOMMAND` processing; only WebView2 needs explicit
    // forwarding.
    if (!isInWebView || !window->menu || window->isFullScreen || window->isInMenuLoop) {
        return false;
    }
    if (virtualKey == VK_MENU) {
        if (isDown) {
            window->isAltAlone = true;
            return false;
        }
        if (!window->isAltAlone) {
            return false;
        }
        window->isAltAlone = false;
        openMenuBar(window, 0);
        return true;
    }
    if (!isDown) {
        return false;
    }
    if (virtualKey == VK_F10 && !isHeld(VK_SHIFT) && !isHeld(VK_CONTROL)) {
        openMenuBar(window, 0);
        return true;
    }
    if (isSystemKey && isHeld(VK_MENU) && !isHeld(VK_CONTROL) && window->mnemonics) {
        // Unshifted character for `virtualKey` (letters come back uppercase).
        wchar_t character = (wchar_t)towlower((wint_t)MapVirtualKeyW(virtualKey, MAPVK_VK_TO_CHAR));
        if (character && wcschr(window->mnemonics, character)) {
            openMenuBar(window, character);
            return true;
        }
    }
    return false;
}

bool WLHandleShortcutMessage(const MSG *message) {
    if (message->message != WM_KEYDOWN && message->message != WM_SYSKEYDOWN) {
        return false;
    }
    HWND root = GetAncestor(message->hwnd, GA_ROOT);
    for (WLWindow *window = WLWindows; window; window = window->next) {
        if (window->handle == root) {
            return WLWindowHandleKey(window, (UINT)message->wParam, true, message->message == WM_SYSKEYDOWN, false);
        }
    }
    return false;
}

void WLWindowFreeMenuBar(WLWindow *window) {
    free(window->shortcuts);
    free(window->mnemonics);
    window->shortcuts = NULL;
    window->shortcutCount = 0;
    window->mnemonics = NULL;
    if (window->pendingMenuBar) {
        WLMenuBarFree(window->pendingMenuBar);
        window->pendingMenuBar = NULL;
    }
}
