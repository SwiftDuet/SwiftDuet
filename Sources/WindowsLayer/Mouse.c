// Where the mouse is over the windows, whether they're active or not.
//
// The webviews' windows belong to another process, so the mouse's messages don't reach the windows around them. The
// system reports every movement of the mouse as raw input instead, even while another application is active.

#include "Internal.h"

/// The last position of the mouse, in pixels.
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
