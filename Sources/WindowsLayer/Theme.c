// The applications' light or dark theme, and the system's announcements of its changes.

#include "Internal.h"
#include <wchar.h>

/// Window class of the hidden window that receives the system's announcements of a change of theme.
#define THEME_CLASS L"SwiftDuet.Theme"

/// Callback registered by ``WLObserveAppTheme``; set before creating the theme window and cleared only if creating it
/// fails.
static WLAppThemeHandler _Nullable themeHandler;

bool WLIsAppThemeDark(void) {
    DWORD value = 1;
    DWORD size = sizeof(value);
    LSTATUS status = RegGetValueW(
        HKEY_CURRENT_USER,
        L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
        L"AppsUseLightTheme",
        RRF_RT_REG_DWORD,
        NULL,
        &value,
        &size
    );
    // Applications default to the light theme if the registry value is absent.
    return status == ERROR_SUCCESS && value == 0;
}

/// Window procedure of the theme window; calls the handler when the system announces a change of its colours.
static LRESULT CALLBACK themeProcedure(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    // The system broadcasts `"ImmersiveColorSet"` when the user switches between light and dark mode, and when the
    // accent colour changes.
    if (message == WM_SETTINGCHANGE && lParam && wcscmp((const wchar_t *)lParam, L"ImmersiveColorSet") == 0) {
        WLDarkMenusThemeChanged();
        WLAppThemeHandler _Nullable handler = themeHandler;
        if (handler) {
            handler();
        }
    }
    return DefWindowProcW(window, message, wParam, lParam);
}

/// Creates the theme window on the windows thread, writing the outcome into the `HRESULT` that `payload` points to.
static void makeThemeWindow(void *payload) {
    HRESULT *result = payload;
    WLRegisterClass(THEME_CLASS, NULL, themeProcedure);
    // A top-level window that is never shown, because message-only windows don't receive broadcasts such as
    // `WM_SETTINGCHANGE`; `WS_EX_TOOLWINDOW` keeps it off the taskbar.
    HWND window = WLMakeWindow(THEME_CLASS, L"", WS_POPUP, WS_EX_TOOLWINDOW, NULL);
    *result = window ? S_OK : WLLastResult();
}

WLResult WLObserveAppTheme(WLAppThemeHandler handler) {
    if (themeHandler) {
        return HRESULT_FROM_WIN32(ERROR_ALREADY_INITIALIZED);
    }
    HRESULT result = WLStart();
    if (FAILED(result)) {
        return result;
    }
    themeHandler = handler;
    HRESULT creation = E_ABORT;
    WLRun(makeThemeWindow, &creation);
    if (FAILED(creation)) {
        themeHandler = NULL;
    }
    return creation;
}
