// The windows' thread, and the work that the others leave to it.

#include "Internal.h"
#include <process.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <wchar.h>

// The libraries of Windows that the layer uses.
#pragma comment(lib, "advapi32")
#pragma comment(lib, "comdlg32")
#pragma comment(lib, "dwmapi")
#pragma comment(lib, "gdi32")
#pragma comment(lib, "ole32")
#pragma comment(lib, "shell32")
#pragma comment(lib, "shlwapi")
#pragma comment(lib, "user32")
#pragma comment(lib, "uuid")

/// The message that tells the hub that there's work.
#define WORK_MESSAGE (WM_APP)

/// Work in the queue.
typedef struct WorkItem {
    struct WorkItem *next;
    WLWork work;
    void *payload;
    /// The event that ends the wait for the work, or `NULL` if no one waits. If someone does, the item is theirs.
    HANDLE done;
} WorkItem;

/// The state of the thread, in one process.
typedef enum {
    ThreadIdle,
    ThreadRunning,
    ThreadStopped,
} ThreadState;

/// Protects the thread's state.
static SRWLOCK stateLock = SRWLOCK_INIT;
static ThreadState state = ThreadIdle;
static HANDLE thread;
static unsigned threadID;

/// Protects the queue, which isn't used by messages: another process can send them.
static SRWLOCK queueLock = SRWLOCK_INIT;
static WorkItem *firstItem;
static WorkItem *lastItem;
/// The window that receives the messages about the queue, while the thread takes work.
static HWND hub;

/// Receives the problems.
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
    // The system ends its messages with a line break.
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

/// Takes the first item of the queue, or `NULL` if it's empty.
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

/// Does the work in the queue. Work that handles messages, as a dialog does, may do the rest of the queue's meanwhile.
static void runItems(void) {
    for (WorkItem *item = takeItem(); item; item = takeItem()) {
        HANDLE done = item->done;
        item->work(item->payload);
        if (done) {
            // The item may no longer exist once this is known.
            SetEvent(done);
        }
        else {
            free(item);
        }
    }
}

/// Handles the messages of the hub.
static LRESULT CALLBACK hubProcedure(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    switch (message) {
    case WORK_MESSAGE:
        runItems();
        return 0;
    case WM_INPUT:
        WLMouseMoved();
        // Raw input must reach the system, to be freed.
        break;
    }
    return DefWindowProcW(window, message, wParam, lParam);
}

/// Puts an item in the queue.
///
/// - Returns: Whether the thread takes work.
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
    // Each item has a message, so that those that come while one handles messages are done. It can only fail when the
    // system's own queue is full, and then the messages already there do this item too.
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

/// What starting the thread passes to it.
typedef struct {
    HANDLE ready;
    HRESULT result;
} Start;

/// Handles the messages of the windows, until the thread is told to end.
static unsigned __stdcall threadMain(void *argument) {
    Start *start = argument;
    // WebView2 and the system's dialogs need it.
    HRESULT result = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    bool isInitialized = SUCCEEDED(result);
    if (isInitialized) {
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
            // The keys that go to the webview's page never come here, and WebView2 reports them instead.
            if (WLHandleShortcutMessage(&message) || WLHandleDialogMessage(&message)) {
                continue;
            }
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
        // Their owners wait for them.
        WLModalDialogEndAll();
        while (WLWindows) {
            WLWindowEnd(WLWindows);
        }
        WLOverlayEndAll();
        // An icon left in the notification area would stay there until the pointer passed over it.
        while (WLStatusItems) {
            WLStatusItemEnd(WLStatusItems);
        }
        AcquireSRWLockExclusive(&queueLock);
        HWND window = hub;
        hub = NULL;
        ReleaseSRWLockExclusive(&queueLock);
        DestroyWindow(window);
        // No one waits for what wasn't done.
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
        // The process must be aware of each screen's scale before its first window. It's refused when the application's
        // manifest already says so.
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

/// Ends the thread's loop, and those of the dialogs that are open.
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
