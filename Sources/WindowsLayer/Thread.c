// Dedicated windows UI thread and cross-thread work queue.

#include "Internal.h"
#include <process.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <wchar.h>

// Windows system libraries linked by WindowsLayer.
#pragma comment(lib, "advapi32")
#pragma comment(lib, "comdlg32")
#pragma comment(lib, "dwmapi")
#pragma comment(lib, "gdi32")
#pragma comment(lib, "ole32")
#pragma comment(lib, "shell32")
#pragma comment(lib, "shlwapi")
#pragma comment(lib, "user32")
#pragma comment(lib, "uuid")

/// Message posted to the hub window to drain the queued work items.
#define WORK_MESSAGE (WM_APP)

/// A queued work item for the windows thread.
typedef struct WorkItem {
    struct WorkItem *next;
    WLWork work;
    void *payload;
    /// Completion event for synchronous ``WLRun`` calls, or `NULL` for asynchronous ``WLPost`` calls (stack-allocated by
    /// the caller when non-`NULL`).
    HANDLE done;
} WorkItem;

/// Lifecycle state of the windows thread.
typedef enum {
    ThreadIdle,
    ThreadRunning,
    ThreadStopped,
} ThreadState;

/// Protects thread lifecycle state.
static SRWLOCK stateLock = SRWLOCK_INIT;
static ThreadState state = ThreadIdle;
static HANDLE thread;
static unsigned threadID;

/// Protects the work queue (protected separately from the message queue so work cannot be lost if `PostMessageW` fails).
static SRWLOCK queueLock = SRWLOCK_INIT;
static WorkItem *firstItem;
static WorkItem *lastItem;
/// Message-only hub window that receives `WORK_MESSAGE` notifications on the windows thread.
static HWND hub;

/// Diagnostic callback for asynchronous failures.
static void (*_Atomic problemHandler)(WLProblemLevel, const uint16_t *);

// Memory

void *WLAllocate(size_t size) {
    void *memory = calloc(1, size);
    if (!memory) {
        abort();
    }
    return memory;
}

wchar_t *WLCopy(const wchar_t *text) {
    if (!text) {
        return NULL;
    }
    size_t size = (wcslen(text) + 1) * sizeof(wchar_t);
    wchar_t *copy = WLAllocate(size);
    memcpy(copy, text, size);
    return copy;
}

// Problems

void WLSetProblemHandler(void (*handler)(WLProblemLevel, const uint16_t *)) {
    problemHandler = handler;
}

void WLReport(WLProblemLevel level, const wchar_t *format, ...) {
    void (*handler)(WLProblemLevel, const uint16_t *) = problemHandler;
    if (!handler) {
        return;
    }
    wchar_t message[512];
    va_list arguments;
    va_start(arguments, format);
    _vsnwprintf_s(message, ARRAYSIZE(message), _TRUNCATE, format, arguments);
    va_end(arguments);
    handler(level, message);
}

bool WLCheck(HRESULT result, const wchar_t *call) {
    if (FAILED(result)) {
        WLReport(WLProblemWarning, L"%ls failed: 0x%08X", call, (unsigned)result);
    }
    return SUCCEEDED(result);
}

HRESULT WLLastResult(void) {
    DWORD error = GetLastError();
    return error == ERROR_SUCCESS ? E_FAIL : HRESULT_FROM_WIN32(error);
}

size_t WLDescribe(WLResult result, uint16_t *buffer, size_t capacity) {
    if (capacity == 0) {
        return 0;
    }
    DWORD length = FormatMessageW(
        FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS,
        NULL,
        (DWORD)result,
        0,
        buffer,
        (DWORD)capacity,
        NULL
    );
    // `FormatMessageW` appends trailing CR/LF and spaces; trim them.
    while (length > 0 && (buffer[length - 1] == L'\r' || buffer[length - 1] == L'\n' || buffer[length - 1] == L' ')) {
        length -= 1;
    }
    buffer[length] = 0;
    return length;
}

// Windows

void WLRegisterClass(const wchar_t *name, HBRUSH background, WNDPROC procedure) {
    WNDCLASSEXW windowClass = {
        .cbSize = sizeof(WNDCLASSEXW),
        .lpfnWndProc = procedure,
        .hInstance = GetModuleHandleW(NULL),
        .hCursor = LoadCursorW(NULL, (LPCWSTR)IDC_ARROW),
        .hbrBackground = background,
        .lpszClassName = name,
    };
    RegisterClassExW(&windowClass);
}

HWND WLMakeWindow(const wchar_t *className, const wchar_t *title, DWORD style, DWORD extendedStyle, HWND parent) {
    return CreateWindowExW(
        extendedStyle,
        className,
        title,
        style,
        CW_USEDEFAULT,
        CW_USEDEFAULT,
        CW_USEDEFAULT,
        CW_USEDEFAULT,
        parent,
        NULL,
        GetModuleHandleW(NULL),
        NULL
    );
}

// The queue

/// Pops the next work item from the queue, or returns `NULL` if empty.
static WorkItem *takeItem(void) {
    AcquireSRWLockExclusive(&queueLock);
    WorkItem *item = firstItem;
    if (item) {
        firstItem = item->next;
        if (!firstItem) {
            lastItem = NULL;
        }
    }
    ReleaseSRWLockExclusive(&queueLock);
    return item;
}

/// Drains and executes all queued work items. Items that enter a modal loop (such as dialogs) may pump subsequent
/// `WORK_MESSAGE` deliveries re-entrantly.
static void runItems(void) {
    for (WorkItem *item = takeItem(); item; item = takeItem()) {
        HANDLE done = item->done;
        item->work(item->payload);
        if (done) {
            // Signalling `done` unblocks the caller, which immediately invalidates the stack-allocated `item`.
            SetEvent(done);
        }
        else {
            free(item);
        }
    }
}

/// Window procedure for the hidden message-only hub window, which also receives raw input and global hotkeys.
static LRESULT CALLBACK hubProcedure(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    switch (message) {
    case WORK_MESSAGE:
        runItems();
        return 0;
    case WM_HOTKEY:
        WLHotkeyPressed(wParam);
        return 0;
    case WM_INPUT:
        WLMouseMoved();
        // Forward raw input to `DefWindowProcW` so the system frees the input buffer.
        break;
    }
    return DefWindowProcW(window, message, wParam, lParam);
}

/// Appends `item` to the work queue and notifies the hub window.
///
/// - Returns: `true` if the thread is active and accepted the item.
static bool enqueue(WorkItem *item) {
    AcquireSRWLockExclusive(&queueLock);
    HWND window = hub;
    if (window) {
        if (lastItem) {
            lastItem->next = item;
        }
        else {
            firstItem = item;
        }
        lastItem = item;
    }
    ReleaseSRWLockExclusive(&queueLock);
    if (!window) {
        return false;
    }
    // Post one `WORK_MESSAGE` per item so items queued while a modal dialog loop is active still get dispatched. Even if
    // `PostMessageW` fails when the message queue is full, already-posted `WORK_MESSAGE` deliveries drain the list.
    PostMessageW(window, WORK_MESSAGE, 0, 0);
    return true;
}

void WLPost(WLWork work, void *payload) {
    WorkItem *item = WLNew(WorkItem);
    item->work = work;
    item->payload = payload;
    if (!enqueue(item)) {
        free(item);
    }
}

void WLRun(WLWork work, void *payload) {
    if (GetCurrentThreadId() == threadID) {
        work(payload);
        return;
    }
    WorkItem item = {.work = work, .payload = payload, .done = CreateEventW(NULL, TRUE, FALSE, NULL)};
    if (!item.done) {
        abort();
    }
    if (enqueue(&item)) {
        WaitForSingleObject(item.done, INFINITE);
    }
    CloseHandle(item.done);
}

HWND WLHub(void) {
    return hub;
}

// The thread

/// Startup handshake payload passed to the windows thread entry point.
typedef struct {
    HANDLE ready;
    HRESULT result;
} Start;

/// Entry point for the windows thread; pumps messages until ``WLStop`` posts quit.
static unsigned __stdcall threadMain(void *argument) {
    Start *start = argument;
    // WebView2 and Win32 shell/file dialogs require STA COM initialisation.
    HRESULT result = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    bool isInitialized = SUCCEEDED(result);
    if (isInitialized) {
        WLDarkMenusStart();
        WLRegisterClass(L"SwiftDuet.Hub", NULL, hubProcedure);
        HWND window = WLMakeWindow(L"SwiftDuet.Hub", L"", 0, 0, HWND_MESSAGE);
        if (window) {
            AcquireSRWLockExclusive(&queueLock);
            hub = window;
            ReleaseSRWLockExclusive(&queueLock);
        }
        else {
            result = WLLastResult();
        }
    }
    start->result = result;
    SetEvent(start->ready);
    if (SUCCEEDED(result)) {
        MSG message;
        while (GetMessageW(&message, NULL, 0, 0) > 0) {
            // WebView2 captures keystrokes destined for the page and forwards unhandled accelerators separately.
            if (WLHandleShortcutMessage(&message) || WLHandleDialogMessage(&message)) {
                continue;
            }
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
        // Wait/dismiss open dialogs before tearing down their owner windows.
        WLModalDialogEndAll();
        while (WLWindows) {
            WLWindowEnd(WLWindows);
        }
        WLWebViewEndSpare();
        WLOverlayEndAll();
        // Explicitly remove tray icons so ghost icons do not linger in the notification area until hovered.
        while (WLStatusItems) {
            WLStatusItemEnd(WLStatusItems);
        }
        WLToastEnd();
        AcquireSRWLockExclusive(&queueLock);
        HWND window = hub;
        hub = NULL;
        ReleaseSRWLockExclusive(&queueLock);
        DestroyWindow(window);
        // Unblock any threads still waiting on unexecuted synchronous work items.
        for (WorkItem *item = takeItem(); item; item = takeItem()) {
            if (item->done) {
                SetEvent(item->done);
            }
        }
    }
    if (isInitialized) {
        CoUninitialize();
    }
    return 0;
}

WLResult WLStart(void) {
    AcquireSRWLockExclusive(&stateLock);
    HRESULT result = S_OK;
    if (state == ThreadStopped) {
        result = E_ABORT;
    }
    else if (state == ThreadIdle) {
        // Enable per-monitor DPI v2 awareness before creating any windows; fails with `ERROR_ACCESS_DENIED` if already
        // set in the application manifest.
        if (!SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
            && GetLastError() != ERROR_ACCESS_DENIED) {
            WLCheck(WLLastResult(), L"SetProcessDpiAwarenessContext");
        }
        Start start = {.ready = CreateEventW(NULL, TRUE, FALSE, NULL), .result = E_FAIL};
        thread = start.ready ? (HANDLE)_beginthreadex(NULL, 0, threadMain, &start, 0, &threadID) : NULL;
        if (thread) {
            WaitForSingleObject(start.ready, INFINITE);
            result = start.result;
        }
        else {
            result = E_FAIL;
        }
        if (start.ready) {
            CloseHandle(start.ready);
        }
        state = SUCCEEDED(result) ? ThreadRunning : ThreadStopped;
    }
    ReleaseSRWLockExclusive(&stateLock);
    return result;
}

/// Posts `WM_QUIT` to exit the thread's message loop (and any nested modal loops).
static void quit(void *payload) {
    (void)payload;
    PostQuitMessage(0);
}

void WLStop(void) {
    AcquireSRWLockExclusive(&stateLock);
    bool isRunning = state == ThreadRunning;
    state = ThreadStopped;
    ReleaseSRWLockExclusive(&stateLock);
    if (isRunning) {
        WLPost(quit, NULL);
        WaitForSingleObject(thread, 3000);
    }
}

bool WLIsProcessEnding(void) {
    // Documented, but in no header of the SDK. Linking `ntdll.lib` could also replace functions of the C runtime.
    typedef BOOLEAN(NTAPI * IsShutdownInProgress)(void);
    HMODULE library = GetModuleHandleW(L"ntdll.dll");
    IsShutdownInProgress isShutdownInProgress =
        library ? (IsShutdownInProgress)(void *)GetProcAddress(library, "RtlDllShutdownInProgress") : NULL;
    return isShutdownInProgress && isShutdownInProgress();
}
