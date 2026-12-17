// Tracks cursor entry/exit across windows regardless of active focus.
//
// Because WebView2 renders in out-of-process child windows that swallow normal `WM_MOUSEMOVE` messages, this module
// registers for global raw mouse input so pointer movements are observed even when another process or window is active.

#include "Internal.h"

/// Most recently observed cursor position in screen pixels.
static POINT lastPosition;

void WLMouseStart(void) {
    static bool isStarted;
    if (isStarted) {
        return;
    }
    isStarted = true;
    RAWINPUTDEVICE mouse = {
        .usUsagePage = 0x01,
        .usUsage = 0x02,
        .dwFlags = RIDEV_INPUTSINK,
        .hwndTarget = WLHub(),
    };
    if (!RegisterRawInputDevices(&mouse, 1, sizeof(mouse))) {
        WLCheck(WLLastResult(), L"RegisterRawInputDevices");
    }
}

void WLMouseMoved(void) {
    POINT position = {0};
    GetCursorPos(&position);
    if (position.x == lastPosition.x && position.y == lastPosition.y) {
        return;
    }
    lastPosition = position;
    for (WLWindow *window = WLWindows; window; window = window->next) {
        WLWindowMouseMoved(window, position);
    }
}
