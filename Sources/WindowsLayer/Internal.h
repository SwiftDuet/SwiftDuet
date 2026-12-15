// What the layer's files share.

#ifndef WINDOWSLAYER_INTERNAL_H
#define WINDOWSLAYER_INTERNAL_H

#define WIN32_LEAN_AND_MEAN
// The macros with which C calls COM objects.
#define COBJMACROS
#include <windows.h>
#include <ole2.h>

#include "WindowsLayer.h"

// Memory

/// Allocates memory filled with zeros. Without memory, the process ends.
void *WLAllocate(size_t size);

/// A new value of a type, filled with zeros, which must be freed.
#define WLNew(Type) ((Type *)WLAllocate(sizeof(Type)))

/// A copy of a text, which must be freed, or `NULL` if there's no text.
wchar_t *WLCopy(const wchar_t *text);

// Problems

/// Reports a problem, as `printf` would write it.
void WLReport(WLProblemLevel level, const wchar_t *format, ...);

/// Whether a call succeeded. If it didn't, a warning that names it is reported.
bool WLCheck(HRESULT result, const wchar_t *call);

/// The last error of the calling thread, as a result.
HRESULT WLLastResult(void);

// The thread

/// Work for the windows' thread.
typedef void (*WLWork)(void *payload);

/// Leaves work to the windows' thread. If it doesn't run, nothing is done.
void WLPost(WLWork work, void *payload);

/// Has the windows' thread do work, and waits for it. If it doesn't run, nothing is done.
void WLRun(WLWork work, void *payload);

/// The window of the thread's that receives messages and is never shown.
HWND WLHub(void);

/// Registers a class of windows, without doing anything if it was already registered.
void WLRegisterClass(const wchar_t *name, HBRUSH background, WNDPROC procedure);

/// Creates a hidden window, with the size and position that the system chooses, or `NULL` if it can't.
HWND WLMakeWindow(const wchar_t *className, const wchar_t *title, DWORD style, DWORD extendedStyle, HWND parent);

// Menu bars

/// The message that tells a window to show the menu bar that waited for its menus to close.
#define WL_MENU_BAR_MESSAGE (WM_APP + 1)

/// A shortcut that chooses an item of a menu bar before the page receives the key.
typedef struct {
    /// The virtual key.
    UINT virtualKey;
    bool control;
    bool shift;
    bool alt;
    /// The item.
    uint16_t identifier;
} WLMenuShortcut;

/// A menu bar made from its items, and what its window needs to know of it.
typedef struct {
    /// The menu bar, or `NULL` if it has no items.
    HMENU menu;
    /// The shortcuts that choose its items before the page receives the key.
    WLMenuShortcut *shortcuts;
    size_t shortcutCount;
    /// The mnemonics of its menus, in lowercase, ended by a zero.
    wchar_t *mnemonics;
} WLMenuBar;

/// Makes a menu bar from its items. It must be freed with ``WLMenuBarFree``.
WLMenuBar *WLMenuBarCreate(const WLMenuItem *items, size_t count);

/// Frees a menu bar, with its menu, if it still has it.
void WLMenuBarFree(WLMenuBar *bar);

/// Makes a menu that opens on its own, such as a status item's, whose items are those given, as a menu bar's, or
/// `NULL` if there are none. It must be destroyed with `DestroyMenu`.
HMENU WLPopupMenuCreate(const WLMenuItem *items, size_t count);

// Windows

/// Whether a window is minimised, maximised or neither.
typedef enum {
    WLDisplayNormal,
    WLDisplayMinimized,
    WLDisplayMaximized,
} WLDisplayState;

struct WLWindow {
    /// Win32's window.
    HWND handle;
    /// Receives the events.
    WLWindowHandler handler;
    /// Goes with the events.
    void *context;
    /// The limits of the content area's size; zero for none.
    WLSize minimum;
    WLSize maximum;
    bool hasFrame;
    bool canClose;
    bool isOpaque;
    /// The path of the file of the window's icon, or `NULL` if it has none.
    wchar_t *iconPath;
    /// A copy of the bytes of the PNG image of the window's icon, which is used instead of the file's, or `NULL`.
    uint8_t *iconPNG;
    size_t iconPNGLength;
    /// The icons that the window shows, in the sizes of its screen, or `NULL`. The window owns them.
    HICON bigIcon;
    HICON smallIcon;
    /// The last display state that was an event.
    WLDisplayState state;
    /// The last size that was an event.
    WLSize reportedSize;
    /// The last position that was an event.
    WLPoint reportedPosition;
    /// Whether the last event about the focus was that the window gained it.
    bool hasFocus;
    /// Whether the window was shown and not hidden since.
    bool isShown;
    /// Whether the system hid the window with its owner, which was minimised, and hasn't shown it again.
    bool isHiddenWithOwner;
    /// Whether it's a tool window, which the windows that follow the active one don't follow.
    bool isToolWindow;
    /// Whether its owner is the window activated last among those that it can follow.
    bool followsActiveWindow;
    /// The number of activations when it was last activated, which orders the windows; zero if it never was.
    uint64_t activation;
    /// The window whose button in the taskbar flashes for this one's request for the user's attention, this one or an
    /// owner, or `NULL` if it has no request.
    HWND attentionButton;
    /// Whether the last event about the mouse was that it entered.
    bool isMouseInside;
    /// Whether every change is an event.
    bool isReporting;
    /// The edges by which the user resizes the window, or `NULL` if it has none.
    HWND edges;
    /// The webview, or `NULL` if it has none.
    WLWebView *webView;
    /// The overlays in front of the webview, from the one at the bottom, or `NULL` if it has none.
    WLOverlay *overlays;
    /// The window in an overlay that had the keyboard's focus when this one was last active, or `NULL`.
    HWND overlayFocus;
    /// The menu bar that the window shows, or `NULL`. The window destroys it.
    HMENU menu;
    /// The shortcuts that choose items of the menu bar before the page receives the key.
    WLMenuShortcut *shortcuts;
    size_t shortcutCount;
    /// The mnemonics of the menus of the menu bar, in lowercase, ended by a zero, or `NULL`.
    wchar_t *mnemonics;
    /// The menu bar that waits for the window's menus to close, or `NULL`.
    WLMenuBar *pendingMenuBar;
    /// Whether one of the window's menus is open.
    bool isInMenuLoop;
    /// Whether Alt went down in the webview, and no other key since, so that releasing it opens the menu bar.
    bool isAltAlone;
    /// The number of dialogs open over the window.
    int dialogs;
    /// Whether the window must be destroyed when those dialogs end.
    bool isEnding;
    /// The next of the thread's windows.
    struct WLWindow *next;
};

/// The first of the thread's windows.
extern WLWindow *WLWindows;

/// Destroys a window at once, or, if it has dialogs open, when they end.
void WLWindowEnd(WLWindow *window);

/// A dialog is open over a window.
void WLWindowDialogStarted(WLWindow *window);

/// A dialog over a window ended. The window may no longer exist afterwards.
void WLWindowDialogEnded(WLWindow *window);

/// The mouse is at a point of the screen, in pixels.
void WLWindowMouseMoved(WLWindow *window, POINT point);

/// Puts what goes in front of a window's webview there: its overlays, in their order, and its edges, in front of them.
void WLWindowRaiseFront(WLWindow *window);

/// Gives a window a menu bar, which it takes, or keeps it until the window's menus close.
void WLWindowApplyMenuBar(WLWindow *window, WLMenuBar *bar);

/// Tells a window's handler that an item of its menu bar was chosen.
void WLWindowChooseMenuItem(WLWindow *window, uint16_t identifier);

/// A key went down or up in a window, or in its webview, with the modifiers that are held now. The shortcuts of the
/// menu bar choose their items, and in the webview, which keeps them from the window, Alt, F10 and the mnemonics open
/// the menu bar.
///
/// - Returns: Whether the key did one of those, so that no one else must receive it.
bool WLWindowHandleKey(WLWindow *window, UINT virtualKey, bool isDown, bool isSystemKey, bool isInWebView);

/// Handles a message of the thread's loop if it's a key that went down in one of the windows and chose an item of its
/// menu bar.
///
/// - Returns: Whether it was, so that the message isn't dispatched.
bool WLHandleShortcutMessage(const MSG *message);

/// Frees what a window keeps of its menu bar, but the menu, which the window destroys with itself.
void WLWindowFreeMenuBar(WLWindow *window);

// Modal dialogs

/// Gives a message of the thread's loop to the dialog manager if it's for one of the modal dialogs that are shown, which
/// moves between their controls with Tab and chooses their buttons with Return and Escape.
///
/// - Returns: Whether it was, so that the message isn't dispatched.
bool WLHandleDialogMessage(MSG *message);

/// Dismisses the modal dialogs that are shown, as the thread ends.
void WLModalDialogEndAll(void);

// Icons

/// Makes an icon from a PNG image in memory, which fits in a square of the given side, or `NULL` if it can't, with the
/// reason in `failure`. It must be destroyed with `DestroyIcon`.
HICON WLIconFromPNG(const uint8_t *png, size_t length, int side, HRESULT *failure);

// Status items

/// The first of the thread's status items.
extern WLStatusItem *WLStatusItems;

/// Removes a status item from the notification area and destroys it, at once, or, if its menu is open, when the menu
/// closes.
void WLStatusItemEnd(WLStatusItem *item);

// Overlays

/// Puts a window's overlays in front of its webview, in their order.
void WLWindowRaiseOverlays(const WLWindow *window);

/// Gives a window's overlays their rectangles again, as its screen's scale changed.
void WLWindowPlaceOverlays(const WLWindow *window);

/// Whether one of a window's overlays is, or has in it, a window of Win32's.
bool WLWindowHasInOverlay(const WLWindow *window, HWND handle);

/// Takes a window's overlays away from it, and keeps them, as the window is about to be destroyed.
void WLWindowParkOverlays(WLWindow *window);

/// Destroys the windows of every overlay, as the thread ends.
void WLOverlayEndAll(void);

// The edges of windows without a frame

/// Creates the edges of a window, which are hidden until ``WLEdgesUpdate``.
HWND WLEdgesCreate(HWND parent);

/// Puts the edges around the content area, in front of the webview and the overlays. A maximised window has none.
void WLEdgesUpdate(HWND edges);

// The mouse

/// Starts following the mouse over the windows, until the thread ends.
void WLMouseStart(void);

/// The mouse moved, or one of its buttons changed.
void WLMouseMoved(void);

// Webviews

/// The window moved, which the webview must know to place its menus and other windows of its own.
void WLWebViewParentMoved(WLWebView *view);

/// Makes a webview as large as its window's content area.
void WLWebViewFill(WLWebView *view);

/// The window can, or can't, be seen.
void WLWebViewSetVisible(WLWebView *view, bool isVisible);

/// The window has the keyboard, and gives it to the page.
void WLWebViewTakeFocus(WLWebView *view);

/// Closes a webview, whose window is about to be destroyed.
void WLWebViewClose(WLWebView *view);

#endif
