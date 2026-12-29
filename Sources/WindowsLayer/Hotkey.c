// Hotkeys: the windows' own, and those that the system gives from any application.

#include "Internal.h"
#include <stdlib.h>
#include <string.h>

// Windows' hotkeys

/// Asynchronous request posted to the windows thread to replace a window's hotkeys.
typedef struct {
    WLWindow *window;
    WLHotkey *hotkeys;
    size_t count;
} HotkeysCall;

/// Resolves the copied hotkeys against the active keyboard layout and gives them to the window.
static void setHotkeys(void *payload) {
    HotkeysCall *call = payload;
    WLWindow *window = call->window;
    free(window->hotkeys);
    window->hotkeys = WLAllocate((call->count + 1) * sizeof(WLMenuShortcut));
    window->hotkeyCount = 0;
    for (size_t index = 0; index < call->count; index++) {
        const WLHotkey *hotkey = &call->hotkeys[index];
        WLMenuShortcut *entry = &window->hotkeys[window->hotkeyCount];
        if (WLShortcutResolve(&hotkey->shortcut, entry)) {
            entry->identifier = hotkey->identifier;
            window->hotkeyCount += 1;
        }
        else {
            WLReport(
                WLProblemWarning,
                L"No key of the keyboard types '%lc' without Ctrl and Alt: the hotkey with it won't work",
                hotkey->shortcut.character
            );
        }
    }
    free(call->hotkeys);
    free(call);
}

void WLWindowSetHotkeys(WLWindow *window, const WLHotkey *hotkeys, size_t count) {
    HotkeysCall *call = WLNew(HotkeysCall);
    call->window = window;
    call->count = hotkeys ? count : 0;
    call->hotkeys = WLAllocate((call->count + 1) * sizeof(WLHotkey));
    if (call->count) {
        memcpy(call->hotkeys, hotkeys, call->count * sizeof(WLHotkey));
    }
    WLPost(setHotkeys, call);
}

// Global hotkeys

/// Callback that receives the presses. Used only on the windows thread.
static WLHotkeyHandler _Nullable pressHandler;
/// Identifiers of the registered hotkeys. Used only on the windows thread.
static uint16_t *registered;
static size_t registeredCount;

/// Parameters and results of a ``WLRegisterGlobalHotkeys`` call.
typedef struct {
    const WLHotkey *hotkeys;
    size_t count;
    WLHotkeyHandler handler;
    WLHotkeyResult *results;
} Registration;

/// Registers one hotkey with the hub window, which receives its `WM_HOTKEY` messages.
static WLHotkeyResult registerHotkey(const WLHotkey *hotkey) {
    WLMenuShortcut key = {0};
    if (!WLShortcutResolve(&hotkey->shortcut, &key)) {
        return (WLHotkeyResult){.outcome = WLHotkeyHasNoKey};
    }
    // Holding the keys down doesn't press the hotkey again.
    UINT modifiers = MOD_NOREPEAT | (key.control ? MOD_CONTROL : 0) | (key.shift ? MOD_SHIFT : 0)
        | (key.alt ? MOD_ALT : 0);
    if (RegisterHotKey(WLHub(), hotkey->identifier, modifiers, key.virtualKey)) {
        return (WLHotkeyResult){.outcome = WLHotkeyRegistered};
    }
    HRESULT error = WLLastResult();
    bool isTaken = error == HRESULT_FROM_WIN32(ERROR_HOTKEY_ALREADY_REGISTERED);
    return (WLHotkeyResult){.outcome = isTaken ? WLHotkeyTaken : WLHotkeyRefused, .error = error};
}

/// Replaces the registered hotkeys, on the windows thread, which owns the hub window.
static void registerAll(void *payload) {
    Registration *registration = payload;
    for (size_t index = 0; index < registeredCount; index++) {
        UnregisterHotKey(WLHub(), registered[index]);
    }
    free(registered);
    registered = WLAllocate((registration->count + 1) * sizeof(uint16_t));
    registeredCount = 0;
    pressHandler = registration->handler;
    for (size_t index = 0; index < registration->count; index++) {
        registration->results[index] = registerHotkey(&registration->hotkeys[index]);
        if (registration->results[index].outcome == WLHotkeyRegistered) {
            registered[registeredCount++] = registration->hotkeys[index].identifier;
        }
    }
}

void WLRegisterGlobalHotkeys(
    const WLHotkey *hotkeys,
    size_t count,
    WLHotkeyHandler handler,
    WLHotkeyResult *results
) {
    HRESULT start = WLStart();
    for (size_t index = 0; index < count; index++) {
        results[index] = (WLHotkeyResult){.outcome = WLHotkeyRefused, .error = FAILED(start) ? start : E_ABORT};
    }
    if (FAILED(start)) {
        return;
    }
    Registration registration = {.hotkeys = hotkeys, .count = count, .handler = handler, .results = results};
    WLRun(registerAll, &registration);
}

void WLHotkeyPressed(WPARAM identifier) {
    // The system's own hotkeys have negative identifiers.
    if (pressHandler && identifier <= UINT16_MAX) {
        pressHandler((uint16_t)identifier);
    }
}
