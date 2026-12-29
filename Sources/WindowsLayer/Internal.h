// Shared internal declarations for WindowsLayer.

#ifndef WINDOWSLAYER_INTERNAL_H
#define WINDOWSLAYER_INTERNAL_H

#define WIN32_LEAN_AND_MEAN
// Macros enabling C vtable calls on COM interfaces.
#define COBJMACROS
#include <windows.h>
#include <ole2.h>

#include "WindowsLayer.h"

// Memory

/// Allocates zero-initialised memory, aborting the process on allocation failure.
void *WLAllocate(size_t size);

/// Allocates a zero-initialised instance of `Type` (caller must `free` it).
#define WLNew(Type) ((Type *)WLAllocate(sizeof(Type)))

/// Returns a heap-allocated copy of `text` (caller must `free` it), or `NULL` if `text` is `NULL`.
wchar_t *WLCopy(const wchar_t *text);

// Problems

/// Reports a formatted diagnostic message.
void WLReport(WLProblemLevel level, const wchar_t *format, ...);

/// Checks whether `result` succeeded, reporting a warning naming `call` if it failed.
bool WLCheck(HRESULT result, const wchar_t *call);

/// Returns the calling thread's last Win32 error converted to an `HRESULT`.
HRESULT WLLastResult(void);

// Thread

/// Work callback scheduled on the windows thread.
typedef void (*WLWork)(void *payload);

/// Queues `work` to run asynchronously on the windows thread (no-op if the thread is not running).
void WLPost(WLWork work, void *payload);

/// Runs `work` synchronously on the windows thread and blocks until it finishes (no-op if the thread is not running).
void WLRun(WLWork work, void *payload);

/// Returns the hidden message-only hub window on the windows thread.
HWND WLHub(void);

/// Registers a window class, ignoring the call if it is already registered.
void WLRegisterClass(const wchar_t *name, HBRUSH background, WNDPROC procedure);

/// Creates a hidden window with default position and size, or returns `NULL` on failure.
HWND WLMakeWindow(const wchar_t *className, const wchar_t *title, DWORD style, DWORD extendedStyle, HWND parent);

// Menu bars

/// Message posted to a window to apply a menu bar update that was deferred while a menu was open.
#define WL_MENU_BAR_MESSAGE (WM_APP + 1)

/// A keyboard shortcut that triggers a menu bar item, or a hotkey, before the key reaches the webview.
typedef struct {
    /// Win32 virtual-key code.
    UINT virtualKey;
    bool control;
    bool shift;
    bool alt;
    /// Target menu item identifier, or hotkey identifier.
    uint16_t identifier;
} WLMenuShortcut;

/// Resolves `shortcut` against the active keyboard layout into `entry`, whose identifier stays `0`.
///
/// - Returns: `false` if no key types the shortcut's character without Ctrl and Alt.
bool WLShortcutResolve(const WLShortcut *shortcut, WLMenuShortcut *entry);

/// Built menu bar state passed to a window.
typedef struct {
    /// Native menu bar handle, or `NULL` if empty.
    HMENU menu;
    /// Shortcuts intercepted before the webview handles key events.
    WLMenuShortcut *shortcuts;
    size_t shortcutCount;
    /// Null-terminated lowercase string of top-level menu mnemonic characters.
    wchar_t *mnemonics;
} WLMenuBar;

/// Builds a menu bar from `items`. Must be freed with ``WLMenuBarFree``.
WLMenuBar *WLMenuBarCreate(const WLMenuItem *items, size_t count);

/// Frees a ``WLMenuBar`` and its `HMENU` if still owned.
void WLMenuBarFree(WLMenuBar *bar);

/// Creates a standalone popup menu (for example, for a status item) from `items`, or `NULL` if empty. Must be
/// destroyed with `DestroyMenu`.
HMENU WLPopupMenuCreate(const WLMenuItem *items, size_t count);

/// Returns a heap-allocated copy of `items` with their titles, for the windows thread to build a menu from, or `NULL`
/// if `count` is `0`. Must be freed with ``WLMenuItemsFree``.
WLMenuItem *WLMenuItemsCopy(const WLMenuItem *items, size_t count);

/// Frees `items`, which ``WLMenuItemsCopy`` made, and their titles.
void WLMenuItemsFree(WLMenuItem *items, size_t count);

// Windows

/// Tracked display state of a window.
typedef enum {
    WLDisplayNormal,
    WLDisplayMinimized,
    WLDisplayMaximized,
} WLDisplayState;

struct WLWindow {
    /// Underlying Win32 window handle.
    HWND handle;
    /// Event callback.
    WLWindowHandler handler;
    /// Caller context passed to `handler`.
    void *context;
    /// Client-area size bounds (zero means unconstrained).
    WLSize minimum;
    WLSize maximum;
    bool hasFrame;
    bool canClose;
    bool isOpaque;
    /// Whether the system draws a material behind the content.
    bool hasBackdrop;
    /// Brush painting an opaque window's content area, owned by the window, or `NULL` for the system window colour.
    HBRUSH background;
    /// Path to the `.ico` file, or `NULL` if none.
    wchar_t *iconPath;
    /// Copied PNG icon bytes (takes precedence over `iconPath`), or `NULL`.
    uint8_t *iconPNG;
    size_t iconPNGLength;
    /// Large and small icons currently loaded for the window's monitor DPI, owned by the window.
    HICON bigIcon;
    HICON smallIcon;
    /// Most recently reported display state.
    WLDisplayState state;
    /// Whether the window is in full screen, without its frame and menu bar.
    bool isFullScreen;
    /// Whether the window is entering or leaving full screen, while its size and position changes aren't reported.
    bool isChangingFullScreen;
    /// Placement and style of the window before it entered full screen.
    WINDOWPLACEMENT windowedPlacement;
    LONG_PTR windowedStyle;
    /// Most recently reported content size.
    WLSize reportedSize;
    /// Most recently reported frame position.
    WLPoint reportedPosition;
    /// Whether the most recent focus event reported that the window gained focus.
    bool hasFocus;
    /// Whether the window is currently shown.
    bool isShown;
    /// Whether the window was hidden because its dynamic owner was minimised, and has not yet been shown again.
    bool isHiddenWithOwner;
    /// Whether this is a tool window (excluded from active-window tracking).
    bool isToolWindow;
    /// Whether this window dynamically tracks the most recently activated eligible window as its owner.
    bool followsActiveWindow;
    /// Monotonic activation sequence number when last activated (used to order dynamic owners), or `0` if never
    /// activated.
    uint64_t activation;
    /// Window whose taskbar button is flashing for this window's attention request (this window or its root owner), or
    /// `NULL`.
    HWND attentionButton;
    /// Whether the most recent pointer event reported that the cursor entered the content area.
    bool isMouseInside;
    /// Whether size, position, and focus events are currently emitted.
    bool isReporting;
    /// Invisible resize-border window for frameless windows, or `NULL`.
    HWND edges;
    /// Attached webview, or `NULL`.
    WLWebView *webView;
    /// Linked list of attached overlays in bottom-to-top z-order, or `NULL`.
    WLOverlay *overlays;
    /// Child control inside an overlay that held keyboard focus when this window was last active, or `NULL`.
    HWND overlayFocus;
    /// Active menu bar handle, or `NULL` (destroyed automatically with the window, except in full screen, when the
    /// window doesn't show it).
    HMENU menu;
    /// Shortcuts intercepted before the webview handles key events.
    WLMenuShortcut *shortcuts;
    size_t shortcutCount;
    /// The window's hotkeys, taken after the menu bar's shortcuts, or `NULL`.
    WLMenuShortcut *hotkeys;
    size_t hotkeyCount;
    /// Null-terminated lowercase string of top-level menu mnemonic characters, or `NULL`.
    wchar_t *mnemonics;
    /// Menu bar update waiting for the active menu loop to finish, or `NULL`.
    WLMenuBar *pendingMenuBar;
    /// Whether a menu in this window is currently open.
    bool isInMenuLoop;
    /// Whether Alt was pressed alone inside the webview without another key, so releasing it opens the menu bar.
    bool isAltAlone;
    /// Number of modal/file/print dialogs currently open over this window.
    int dialogs;
    /// Whether destruction was requested while dialogs were still open and is pending their completion.
    bool isEnding;
    /// Next window in the thread's global `WLWindows` list.
    struct WLWindow *next;
};

/// Head of the thread's linked list of live windows.
extern WLWindow *WLWindows;

/// Destroys `window` immediately, or defers destruction until all open dialogs over it finish.
void WLWindowEnd(WLWindow *window);

/// Increments the active dialog count on `window`.
void WLWindowDialogStarted(WLWindow *window);

/// Decrements the active dialog count on `window` and destroys it if destruction was deferred. `window` may be invalid
/// after this call.
void WLWindowDialogEnded(WLWindow *window);

/// Updates pointer enter/leave tracking for `window` given the screen cursor position in pixels.
void WLWindowMouseMoved(WLWindow *window, POINT point);

/// Restacks windows above the webview: overlays in z-order, with resize edges on top.
void WLWindowRaiseFront(WLWindow *window);

/// Applies `bar` to `window` immediately, or defers it if a menu is currently open. Takes ownership of `bar`.
void WLWindowApplyMenuBar(WLWindow *window, WLMenuBar *bar);

/// Notifies `window`'s handler that menu item `identifier` was chosen.
void WLWindowChooseMenuItem(WLWindow *window, uint16_t identifier);

/// Notifies `window`'s handler that its hotkey `identifier` was pressed.
void WLWindowPressHotkey(WLWindow *window, uint16_t identifier);

/// Processes a key-down or key-up event from `window` or its webview. Dispatches intercepted menu shortcuts and
/// hotkeys and, when originating in the webview, handles Alt, F10, and menu mnemonics to open the menu bar.
///
/// - Returns: `true` if the key event was handled and must not be forwarded further.
bool WLWindowHandleKey(WLWindow *window, UINT virtualKey, bool isDown, bool isSystemKey, bool isInWebView);

/// Checks whether a thread-loop `MSG` is a key-down for an intercepted menu shortcut or hotkey and dispatches it if so.
///
/// - Returns: `true` if handled (so the caller should not translate/dispatch the message).
bool WLHandleShortcutMessage(const MSG *message);

/// Frees a window's menu bar metadata (the `HMENU` itself is destroyed automatically with the window).
void WLWindowFreeMenuBar(WLWindow *window);

// Dark menus

/// Asks the system to draw the process's menus dark in dark mode. The windows thread calls it before it makes any
/// window; does nothing without the `WindowsUndocumentedAPIs` trait, nor before Windows 10 version 1809.
void WLDarkMenusStart(void);

/// Has the menus follow a change between light and dark mode.
void WLDarkMenusThemeChanged(void);

/// Draws `window`'s menu bar dark, in dark mode, when `message` is one of those that draw it.
///
/// - Returns: `true` if handled (with `*answer` set); `false` for the system to handle the message.
bool WLDarkMenuBarReceive(const WLWindow *window, UINT message, WPARAM wParam, LPARAM lParam, LRESULT *answer);

// Hotkeys

/// Passes on a `WM_HOTKEY` that the hub window received, with the hotkey's `identifier`.
void WLHotkeyPressed(WPARAM identifier);

// Dialogs

/// Result returned when a file or print dialog is cancelled by the user or programmatically.
#define WL_CANCELLED HRESULT_FROM_WIN32(ERROR_CANCELLED)

// Modal dialogs

/// Forwards a thread-loop `MSG` to the dialog manager (`IsDialogMessageW`) if it belongs to an open modal dialog,
/// enabling Tab navigation and Return/Escape handling.
///
/// - Returns: `true` if handled (so the caller should not translate/dispatch the message).
bool WLHandleDialogMessage(MSG *message);

/// Dismisses all open modal dialogs during thread shutdown.
void WLModalDialogEndAll(void);

// Icons

/// Decodes a PNG image in memory and scales it proportionally into a square `HICON` of `side` pixels, or returns `NULL`
/// on failure (writing the `HRESULT` to `failure`). Caller must destroy the icon with `DestroyIcon`.
HICON WLIconFromPNG(const uint8_t *png, size_t length, int side, HRESULT *failure);

// Status items

/// Head of the thread's linked list of live status items.
extern WLStatusItem *WLStatusItems;

/// Removes `item` from the notification area and destroys it immediately, or defers until its context menu closes.
void WLStatusItemEnd(WLStatusItem *item);

// Toasts

/// Stops receiving clicks on toasts, during thread shutdown.
void WLToastEnd(void);

// Overlays

/// Reorders `window`'s overlays in front of its webview according to their z-order.
void WLWindowRaiseOverlays(const WLWindow *window);

/// Repositions `window`'s overlays after a monitor DPI scale change.
void WLWindowPlaceOverlays(const WLWindow *window);

/// Returns `true` if `handle` is one of `window`'s overlay host windows or a descendant of one.
bool WLWindowHasInOverlay(const WLWindow *window, HWND handle);

/// Detaches and retains `window`'s overlays just before `window` is destroyed.
void WLWindowParkOverlays(WLWindow *window);

/// Destroys all overlay host windows during thread shutdown.
void WLOverlayEndAll(void);

// Frameless resize edges

/// Creates the invisible resize-border window for `parent` (initially hidden until ``WLEdgesUpdate``).
HWND WLEdgesCreate(HWND parent);

/// Updates the resize-border window's hollow region and places it above the webview and overlays (hidden when
/// maximised).
void WLEdgesUpdate(HWND edges);

// Mouse tracking

/// Registers raw mouse input on the hub window to track cursor movement across all windows until thread exit.
void WLMouseStart(void);

/// Polls the cursor position and updates mouse enter/leave state across all windows.
void WLMouseMoved(void);

// Webviews

/// Notifies the webview that its parent window moved so WebView2 can reposition popups and dropdowns.
void WLWebViewParentMoved(WLWebView *view);

/// Resizes the webview to fill its parent window's content area.
void WLWebViewFill(WLWebView *view);

/// Updates the webview's visibility when its parent window is shown or hidden.
void WLWebViewSetVisible(WLWebView *view, bool isVisible);

/// Transfers keyboard focus to the webview when its parent window is focused.
void WLWebViewTakeFocus(WLWebView *view);

/// Closes and tears down a webview before its parent window is destroyed.
void WLWebViewClose(WLWebView *view);

/// Closes the spare webview, if there's one that no window has taken.
void WLWebViewEndSpare(void);

#endif
