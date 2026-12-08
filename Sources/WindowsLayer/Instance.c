// The instances of an application, which find each other in the user's session.

#include "Internal.h"
#include <stdlib.h>
#include <wchar.h>

/// The class of the window through which the first instance receives the messages of later ones.
#define INSTANCE_CLASS L"SwiftDuet.Instance"

/// Marks the `WM_COPYDATA` that carries an instance's message: `SDI1`.
#define INSTANCE_MESSAGE_KIND 0x31494453

/// Receives the messages of later instances, once this one is the first. It's set before the instance's window exists,
/// and taken away only if the window can't be made.
static WLInstanceMessageHandler _Nullable instanceHandler;

/// The mutex that makes this process the first instance, held until it exits.
static HANDLE instanceMutex;

/// Handles the messages of the instance's window: each `WM_COPYDATA` of the right kind is a message of a later
/// instance, which waits until it's handled.
static LRESULT CALLBACK instanceProcedure(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    if (message != WM_COPYDATA) {
        return DefWindowProcW(window, message, wParam, lParam);
    }
    const COPYDATASTRUCT *data = (const COPYDATASTRUCT *)lParam;
    if (!data || data->dwData != INSTANCE_MESSAGE_KIND || data->cbData % sizeof(wchar_t) != 0) {
        return FALSE;
    }
    // The text that arrives has no zero at its end.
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

/// What ``WLClaimInstance`` passes to the thread to make the instance's window.
typedef struct {
    const wchar_t *name;
    HRESULT result;
} Listening;

/// Makes the window through which the first instance receives the messages of later ones: a window that only receives
/// messages, whose title is the application's name, by which they find it.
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
    // `Local\` keeps it to the user's session.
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
        // Without the window, a later instance would wait for nothing.
        instanceHandler = NULL;
        CloseHandle(mutex);
        return listening.result;
    }
    instanceMutex = mutex;
    *isFirst = true;
    return S_OK;
}

WLResult WLSendToFirstInstance(const uint16_t *name, const uint16_t *message, uint32_t timeout) {
    // The first instance may have its mutex and not yet its window, as it starts.
    ULONGLONG deadline = GetTickCount64() + timeout;
    HWND window = FindWindowExW(HWND_MESSAGE, NULL, INSTANCE_CLASS, name);
    while (!window) {
        if (GetTickCount64() >= deadline) {
            return HRESULT_FROM_WIN32(ERROR_TIMEOUT);
        }
        Sleep(50);
        window = FindWindowExW(HWND_MESSAGE, NULL, INSTANCE_CLASS, name);
    }
    // The system gave the foreground to this instance as it was launched; the first one may take it.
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
