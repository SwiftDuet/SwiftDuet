// The menu bars of the windows, and the keys that choose their items.

#include "Internal.h"
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include <wctype.h>

// Text

/// Whether a key is on the part of the keyboard that the system calls extended, which its name depends on.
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

/// Adds the name of a key, as the keyboard's layout says it, such as "Ctrl" or "Del", to a text.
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

/// Adds a shortcut, after a tab, to the text of an item, such as "\tCtrl+Shift+S", which the menu shows on the right.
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

/// The text of an item, with its shortcut, which must be freed.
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

/// The mnemonic of a title, in lowercase: the character after a single `&`; or zero if it has none.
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

// Making a menu bar

/// What a menu bar is made from, and how far it's made.
typedef struct {
    const WLMenuItem *items;
    size_t count;
    /// The next item to add.
    size_t next;
    WLMenuBar *bar;
} Builder;

/// Adds the shortcut of an item to the menu bar's, if a key of the keyboard's layout presses it.
static void addShortcut(Builder *builder, const WLMenuItem *item) {
    const WLShortcut *shortcut = &item->shortcut;
    WLMenuShortcut entry = {
        .virtualKey = shortcut->virtualKey,
        .control = shortcut->control,
        .shift = shortcut->shift,
        .alt = shortcut->alt,
        .identifier = item->identifier,
    };
    if (!shortcut->virtualKey) {
        // The low byte is the key, and the high one the modifiers that the layout types the character with.
        SHORT key = VkKeyScanW(shortcut->character);
        if (key == -1 || (HIBYTE(key) & 6)) {
            WLReport(
                WLProblemWarning,
                L"No key of the keyboard types '%lc' without Ctrl and Alt: the shortcut of the menu item %u won't work",
                shortcut->character,
                (unsigned)item->identifier
            );
            return;
        }
        entry.virtualKey = LOBYTE(key);
        entry.shift = entry.shift || (HIBYTE(key) & 1);
    }
    builder->bar->shortcuts[builder->bar->shortcutCount++] = entry;
}

/// Adds items to a menu, at most `count`, each with the submenu that follows it.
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

/// Makes a menu bar, or a menu whose items are those given, from its items.
static WLMenuBar *build(const WLMenuItem *items, size_t count, bool isMenuBar) {
    WLMenuBar *bar = WLNew(WLMenuBar);
    // At most one for each item.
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
    // Only the menu is needed: no shortcut works while a menu that opens on its own is closed.
    HMENU menu = bar->menu;
    bar->menu = NULL;
    WLMenuBarFree(bar);
    return menu;
}

void WLMenuBarFree(WLMenuBar *bar) {
    if (bar->menu) {
        // It destroys the submenus too.
        DestroyMenu(bar->menu);
    }
    free(bar->shortcuts);
    free(bar->mnemonics);
    free(bar);
}

/// What ``WLWindowSetMenuBar`` passes to the thread: copies of the items and their titles.
typedef struct {
    WLWindow *window;
    WLMenuItem *items;
    size_t count;
} MenuBarCall;

/// Makes a menu bar and gives it to its window.
static void setMenuBar(void *payload) {
    MenuBarCall *call = payload;
    WLMenuBar *bar = WLMenuBarCreate(call->items, call->count);
    WLWindow *window = call->window;
    for (size_t index = 0; index < call->count; index++) {
        free((void *)call->items[index].title);
    }
    free(call->items);
    free(call);
    WLWindowApplyMenuBar(window, bar);
}

void WLWindowSetMenuBar(WLWindow *window, const WLMenuItem *items, size_t count) {
    MenuBarCall *call = WLNew(MenuBarCall);
    call->window = window;
    call->count = items ? count : 0;
    if (call->count > 0) {
        call->items = WLAllocate(count * sizeof(WLMenuItem));
        memcpy(call->items, items, count * sizeof(WLMenuItem));
        for (size_t index = 0; index < count; index++) {
            call->items[index].title = WLCopy(items[index].title);
        }
    }
    WLPost(setMenuBar, call);
}

// Keys

/// Whether a key is held now, as far as the messages handled so far say.
static bool isHeld(int virtualKey) {
    return GetKeyState(virtualKey) < 0;
}

/// Opens a window's menu bar, at the menu of a mnemonic, or at the first if it's zero, as the system does when the
/// window has the keyboard.
static void openMenuBar(WLWindow *window, wchar_t mnemonic) {
    PostMessageW(window->handle, WM_SYSCOMMAND, SC_KEYMENU, (LPARAM)mnemonic);
}

/// The key goes down: chooses the item whose shortcut it is.
static bool chooseShortcut(WLWindow *window, UINT virtualKey) {
    bool control = isHeld(VK_CONTROL);
    bool shift = isHeld(VK_SHIFT);
    bool alt = isHeld(VK_MENU);
    for (size_t index = 0; index < window->shortcutCount; index++) {
        const WLMenuShortcut *shortcut = &window->shortcuts[index];
        if (shortcut->virtualKey == virtualKey && shortcut->control == control && shortcut->shift == shift
            && shortcut->alt == alt) {
            WLWindowChooseMenuItem(window, shortcut->identifier);
            return true;
        }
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
    // The window's own messages open the menu bar by themselves.
    if (!isInWebView || !window->menu || window->isInMenuLoop) {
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
        // The character of the key without modifiers; letters are in uppercase.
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
