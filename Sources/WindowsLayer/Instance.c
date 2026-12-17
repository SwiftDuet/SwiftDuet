// Single-instance discovery and message forwarding within a Windows user session.

#include "Internal.h"
#include <stdlib.h>
#include <wchar.h>

/// Window class used by the first instance to receive messages from later instances.
#define INSTANCE_CLASS L"SwiftDuet.Instance"

/// `WM_COPYDATA` tag (`'SDI1'`) identifying a SwiftDuet instance message.
#define INSTANCE_MESSAGE_KIND 0x31494453

/// Callback registered by the first instance; set before creating the message window and cleared only if window creation
/// fails.
static WLInstanceMessageHandler _Nullable instanceHandler;

/// Mutex proving this process is the first instance, held until process exit.
static HANDLE instanceMutex;

/// Window procedure for the first instance's message window; dispatches valid `WM_COPYDATA` payloads synchronously.
static LRESULT CALLBACK instanceProcedure(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    if (message != WM_COPYDATA) {
        return DefWindowProcW(window, message, wParam, lParam);
    }
    const COPYDATASTRUCT *data = (const COPYDATASTRUCT *)lParam;
    if (!data || data->dwData != INSTANCE_MESSAGE_KIND || data->cbData % sizeof(wchar_t) != 0) {
        return FALSE;
    }
    // `WM_COPYDATA` payloads are not guaranteed to be null-terminated.
    size_t length = data->cbData / sizeof(wchar_t);
    wchar_t *text = WLAllocate((length + 1) * sizeof(wchar_t));
    if (length > 0) {
        memcpy(text, data->lpData, data->cbData);
    }
    WLInstanceMessageHandler _Nullable handler = instanceHandler;
    if (handler) {
        handler(text);
    }
    free(text);
    return TRUE;
}

/// Parameters passed to the windows thread to create the first instance's message window.
typedef struct {
    const wchar_t *name;
    HRESULT result;
} Listening;

/// Creates the message-only window titled with the application identifier so later instances can locate it.
static void makeInstanceWindow(void *payload) {
    Listening *listening = payload;
    WLRegisterClass(INSTANCE_CLASS, NULL, instanceProcedure);
    HWND window = WLMakeWindow(INSTANCE_CLASS, listening->name, 0, 0, HWND_MESSAGE);
    listening->result = window ? S_OK : WLLastResult();
}

WLResult WLClaimInstance(const uint16_t *name, WLInstanceMessageHandler handler, bool *isFirst) {
    *isFirst = false;
    if (instanceMutex) {
        return HRESULT_FROM_WIN32(ERROR_ALREADY_INITIALIZED);
    }
    // Scope the mutex to the current user session.
    size_t capacity = wcslen(name) + 32;
    wchar_t *mutexName = WLAllocate(capacity * sizeof(wchar_t));
    swprintf(mutexName, capacity, L"Local\\%ls.SwiftDuet", name);
    HANDLE mutex = CreateMutexW(NULL, FALSE, mutexName);
    DWORD error = GetLastError();
    free(mutexName);
    if (!mutex) {
        return HRESULT_FROM_WIN32(error);
    }
    if (error == ERROR_ALREADY_EXISTS) {
        CloseHandle(mutex);
        return S_OK;
    }
    HRESULT result = WLStart();
    if (FAILED(result)) {
        CloseHandle(mutex);
        return result;
    }
    instanceHandler = handler;
    Listening listening = {.name = name, .result = E_ABORT};
    WLRun(makeInstanceWindow, &listening);
    if (FAILED(listening.result)) {
        // Without the message window, later instances would wait for a window that will never appear.
        instanceHandler = NULL;
        CloseHandle(mutex);
        return listening.result;
    }
    instanceMutex = mutex;
    *isFirst = true;
    return S_OK;
}

WLResult WLSendToFirstInstance(const uint16_t *name, const uint16_t *message, uint32_t timeout) {
    // The first instance may have acquired the mutex before its message window has finished creating.
    ULONGLONG deadline = GetTickCount64() + timeout;
    HWND window = FindWindowExW(HWND_MESSAGE, NULL, INSTANCE_CLASS, name);
    while (!window) {
        if (GetTickCount64() >= deadline) {
            return HRESULT_FROM_WIN32(ERROR_TIMEOUT);
        }
        Sleep(50);
        window = FindWindowExW(HWND_MESSAGE, NULL, INSTANCE_CLASS, name);
    }
    // Transfer foreground permission from this launching instance to the existing first instance.
    DWORD process = 0;
    GetWindowThreadProcessId(window, &process);
    if (process != 0) {
        AllowSetForegroundWindow(process);
    }
    size_t length = wcslen(message);
    if (length > MAXDWORD / sizeof(wchar_t)) {
        return E_INVALIDARG;
    }
    COPYDATASTRUCT data = {
        .dwData = INSTANCE_MESSAGE_KIND,
        .cbData = (DWORD)(length * sizeof(wchar_t)),
        .lpData = (void *)message,
    };
    DWORD_PTR answer = FALSE;
    if (!SendMessageTimeoutW(window, WM_COPYDATA, 0, (LPARAM)&data, SMTO_ABORTIFHUNG, timeout, &answer)) {
        return WLLastResult();
    }
    return answer ? S_OK : E_FAIL;
}
