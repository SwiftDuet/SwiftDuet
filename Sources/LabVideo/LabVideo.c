// Child window that renders video through a Media Foundation `IMFMediaEngine`.

#define WIN32_LEAN_AND_MEAN
#define COBJMACROS
#include <windows.h>
#include <mfapi.h>
#include <mfmediaengine.h>
#include <stdlib.h>

#include "LabVideo.h"

#pragma comment(lib, "gdi32")
#pragma comment(lib, "mfplat")
#pragma comment(lib, "mfuuid")
#pragma comment(lib, "ole32")
#pragma comment(lib, "oleaut32")
#pragma comment(lib, "user32")

/// Message posted by the Media Engine callback thread when playback fails.
#define FAILED_MESSAGE (WM_APP)

/// Message posted to pause playback.
#define PAUSE_MESSAGE (WM_APP + 1)

/// COM callback listener for `IMFMediaEngine` events.
typedef struct {
    IMFMediaEngineNotify notify;
    LONG references;
    HWND player;
} Listener;

/// Per-window state for a video player control.
typedef struct {
    /// Underlying Media Engine instance, or `NULL` if creation failed.
    IMFMediaEngine *engine;
} Player;

// Media Engine events

static HRESULT STDMETHODCALLTYPE queryInterface(IMFMediaEngineNotify *this, REFIID identifier, void **object) {
    if (!IsEqualIID(identifier, &IID_IUnknown) && !IsEqualIID(identifier, &IID_IMFMediaEngineNotify)) {
        *object = NULL;
        return E_NOINTERFACE;
    }
    *object = this;
    IMFMediaEngineNotify_AddRef(this);
    return S_OK;
}

static ULONG STDMETHODCALLTYPE addReference(IMFMediaEngineNotify *this) {
    return (ULONG)InterlockedIncrement(&((Listener *)this)->references);
}

static ULONG STDMETHODCALLTYPE releaseReference(IMFMediaEngineNotify *this) {
    LONG references = InterlockedDecrement(&((Listener *)this)->references);
    if (references == 0) {
        free(this);
    }
    return (ULONG)references;
}

static HRESULT STDMETHODCALLTYPE receiveEvent(
    IMFMediaEngineNotify *this,
    DWORD event,
    DWORD_PTR first,
    DWORD second
) {
    (void)first;
    (void)second;
    if (event == MF_MEDIA_ENGINE_EVENT_ERROR) {
        PostMessageW(((Listener *)this)->player, FAILED_MESSAGE, 0, 0);
    }
    return S_OK;
}

static IMFMediaEngineNotifyVtbl listenerMethods = {
    .QueryInterface = queryInterface,
    .AddRef = addReference,
    .Release = releaseReference,
    .EventNotify = receiveEvent,
};

// Player window

/// Creates an `IMFMediaEngine` configured to render into `window`, or returns `NULL` on failure.
static IMFMediaEngine *makeEngine(HWND window) {
    // Media Foundation tracks startup reference counts internally and stays initialised until process exit.
    Listener *listener = calloc(1, sizeof(Listener));
    if (!listener || FAILED(MFStartup(MF_VERSION, MFSTARTUP_FULL))) {
        free(listener);
        return NULL;
    }
    listener->notify.lpVtbl = &listenerMethods;
    listener->references = 1;
    listener->player = window;
    IMFMediaEngine *engine = NULL;
    IMFAttributes *attributes = NULL;
    IMFMediaEngineClassFactory *factory = NULL;
    HRESULT result = CoCreateInstance(
        &CLSID_MFMediaEngineClassFactory,
        NULL,
        CLSCTX_INPROC_SERVER,
        &IID_IMFMediaEngineClassFactory,
        (void **)&factory
    );
    if (SUCCEEDED(result) && SUCCEEDED(MFCreateAttributes(&attributes, 3))) {
        IMFAttributes_SetUnknown(attributes, &MF_MEDIA_ENGINE_CALLBACK, (IUnknown *)&listener->notify);
        IMFAttributes_SetUINT64(attributes, &MF_MEDIA_ENGINE_PLAYBACK_HWND, (UINT64)(UINT_PTR)window);
        IMFAttributes_SetUINT32(attributes, &MF_MEDIA_ENGINE_VIDEO_OUTPUT_FORMAT, DXGI_FORMAT_B8G8R8A8_UNORM);
        if (SUCCEEDED(IMFMediaEngineClassFactory_CreateInstance(factory, 0, attributes, &engine))) {
            IMFMediaEngine_SetLoop(engine, TRUE);
        }
        IMFAttributes_Release(attributes);
    }
    if (factory) {
        IMFMediaEngineClassFactory_Release(factory);
    }
    IMFMediaEngineNotify_Release(&listener->notify);
    return engine;
}

/// Attempts to load and play the media file at `path`.
///
/// - Returns: `true` if playback started; asynchronous errors may still occur later via the Media Engine callback.
static bool play(const Player *player, const wchar_t *path) {
    BSTR url = SysAllocString(path);
    bool isStarted = player->engine && url && SUCCEEDED(IMFMediaEngine_SetSource(player->engine, url))
        && SUCCEEDED(IMFMediaEngine_Play(player->engine));
    SysFreeString(url);
    return isStarted;
}

/// Notifies the parent window that the file could not be played.
static void reportFailure(HWND window) {
    NMHDR notification = {.hwndFrom = window, .code = LabVideoFailed};
    SendMessageW(GetParent(window), WM_NOTIFY, 0, (LPARAM)&notification);
}

/// Toggles between playing and pausing the video.
static void toggle(const Player *player) {
    if (!player->engine) {
        return;
    }
    if (IMFMediaEngine_IsPaused(player->engine)) {
        IMFMediaEngine_Play(player->engine);
    }
    else {
        IMFMediaEngine_Pause(player->engine);
    }
}

/// Resizes the video stream to fit the client area while preserving its aspect ratio (letterboxing with black bars).
static void fit(const Player *player, HWND window) {
    IMFMediaEngineEx *engine = NULL;
    if (player->engine
        && SUCCEEDED(IMFMediaEngine_QueryInterface(player->engine, &IID_IMFMediaEngineEx, (void **)&engine))) {
        RECT area = {0};
        GetClientRect(window, &area);
        MFARGB black = {.rgbAlpha = 255};
        IMFMediaEngineEx_UpdateVideoStream(engine, NULL, &area, &black);
        IMFMediaEngineEx_Release(engine);
    }
}

/// Window procedure for player child windows.
static LRESULT CALLBACK playerProcedure(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    Player *player = (Player *)GetWindowLongPtrW(window, GWLP_USERDATA);
    if (!player) {
        return DefWindowProcW(window, message, wParam, lParam);
    }
    switch (message) {
    case WM_SETTEXT:
        // `WM_SETTEXT` carries the file path, which Windows marshals across threads for us.
        if (!play(player, (const wchar_t *)lParam)) {
            reportFailure(window);
        }
        return TRUE;
    case FAILED_MESSAGE:
        reportFailure(window);
        return 0;
    case PAUSE_MESSAGE:
        if (player->engine) {
            IMFMediaEngine_Pause(player->engine);
        }
        return 0;
    case WM_LBUTTONDOWN:
        toggle(player);
        return 0;
    case WM_SIZE:
        fit(player, window);
        return 0;
    case WM_NCDESTROY:
        SetWindowLongPtrW(window, GWLP_USERDATA, 0);
        if (player->engine) {
            IMFMediaEngine_Shutdown(player->engine);
            IMFMediaEngine_Release(player->engine);
        }
        free(player);
        return 0;
    default:
        return DefWindowProcW(window, message, wParam, lParam);
    }
}

void *LabVideoCreate(void *parent) {
    WNDCLASSEXW windowClass = {
        .cbSize = sizeof(WNDCLASSEXW),
        .lpfnWndProc = playerProcedure,
        .hInstance = GetModuleHandleW(NULL),
        .hCursor = LoadCursorW(NULL, (LPCWSTR)IDC_HAND),
        .hbrBackground = (HBRUSH)GetStockObject(BLACK_BRUSH),
        .lpszClassName = L"SwiftDuetLab.Video",
    };
    // Fails harmlessly once the class is already registered.
    RegisterClassExW(&windowClass);
    Player *player = calloc(1, sizeof(Player));
    HWND window = CreateWindowExW(
        0,
        L"SwiftDuetLab.Video",
        NULL,
        WS_CHILD | WS_VISIBLE,
        0,
        0,
        0,
        0,
        parent,
        NULL,
        GetModuleHandleW(NULL),
        NULL
    );
    if (!player || !window) {
        free(player);
        if (window) {
            DestroyWindow(window);
        }
        return NULL;
    }
    player->engine = makeEngine(window);
    SetWindowLongPtrW(window, GWLP_USERDATA, (LONG_PTR)player);
    return window;
}

void LabVideoPlay(void *player, const uint16_t *path) {
    SendMessageW(player, WM_SETTEXT, 0, (LPARAM)path);
}

void LabVideoPause(void *player) {
    PostMessageW(player, PAUSE_MESSAGE, 0, 0);
}
