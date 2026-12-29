// C wrapper over the Windows APIs used by SwiftDuet: windows, menu bars, hotkeys, WebView2 instances, overlays,
// status items, dialogs, clipboard, registry, credentials, and the dedicated UI thread they run on.
//
// This layer is written in C so that only its internal files include the Win32 and WebView2 headers. SwiftDuet's
// `Platforms/Win32` and `Platforms/WebView2` modules call these functions directly.
//
// Win32 windows belong to the thread that creates them, which must pump their messages. This layer runs a dedicated
// windows thread that owns all windows, webviews, and dialogs. System modal loops (such as window resizing/dragging or
// open native dialogs) only block that thread, leaving Swift's main actor responsive.
//
// Public functions may be called from any thread. Functions that return a value block until the windows thread
// completes the request; void functions queue the work and return immediately. Queued work executes in call order, so
// synchronous queries observe the effects of all preceding calls. Event handlers run on the windows thread and must not
// block waiting on another thread that may be waiting on the windows thread.
//
// Strings are null-terminated UTF-16. Input strings passed to functions are copied; strings passed to handlers remain
// valid until the handler returns. Dimensions and coordinates are in points (device-independent units scaled by each
// monitor's DPI).

#ifndef WINDOWSLAYER_H
#define WINDOWSLAYER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#pragma clang assume_nonnull begin

/// Marks a C enum as closed so Swift can switch over its cases exhaustively.
#define WL_CLOSED __attribute__((enum_extensibility(closed)))

/// System result code (equivalent to Windows `HRESULT`): negative values indicate failure.
typedef int32_t WLResult;

/// A size in points.
typedef struct {
    double width;
    double height;
} WLSize;

/// A point in points, relative to the top-left corner of the primary screen.
typedef struct {
    double x;
    double y;
} WLPoint;

/// A rectangle in points.
typedef struct {
    WLPoint origin;
    WLSize size;
} WLRect;

// Thread lifecycle

/// Starts the dedicated windows thread if it is not already running. Functions that create UI objects also start it
/// automatically.
///
/// The thread can only be started once per process; after ``WLStop``, no further work is performed.
WLResult WLStart(void);

/// Closes all open objects and stops the windows thread before process exit.
///
/// Waits up to a few seconds for the thread to exit. Must not be called from the windows thread itself.
void WLStop(void);

/// Returns whether the process is ending and Windows has already terminated every other thread, as while the functions
/// that a DLL registered with `atexit` run. Those of an executable run before, with the other threads alive.
///
/// Nothing may then wait for another thread, nor for a lock or a queue that one may have held. Safe to call from any
/// thread.
bool WLIsProcessEnding(void);

/// Severity level for asynchronous diagnostic messages.
typedef enum WL_CLOSED {
    WLProblemDebug,
    WLProblemWarning,
} WLProblemLevel;

/// Registers a callback that receives diagnostic messages for work executed asynchronously after a function returns.
/// The callback may be invoked on any thread.
void WLSetProblemHandler(void (*_Nullable handler)(WLProblemLevel level, const uint16_t *message));

/// Writes the system error description for `result` into `buffer`.
///
/// - Returns: The number of UTF-16 code units written (excluding the null terminator), or 0 if no description is
///   available.
size_t WLDescribe(WLResult result, uint16_t *buffer, size_t capacity);

// Windows

/// An opaque handle to a native Win32 window.
typedef struct WLWindow WLWindow;

/// Materials that the system can draw behind a window's content.
typedef enum WL_CLOSED {
    /// No material.
    WLBackdropNone,
    /// The material of a long-lived window (`DWMSBT_MAINWINDOW`): Mica.
    WLBackdropMainWindow,
    /// The material of a window with tabs in its title bar (`DWMSBT_TABBEDWINDOW`): Mica Alt.
    WLBackdropTabbedWindow,
    /// The material of a transient window (`DWMSBT_TRANSIENTWINDOW`): Acrylic.
    WLBackdropTransientWindow,
} WLBackdrop;

/// Initial configuration options for creating a window. All properties except title and size are immutable after
/// creation.
typedef struct {
    /// Initial title bar text.
    const uint16_t *title;
    /// Initial size of the client (content) area.
    WLSize contentSize;
    /// Minimum client area size the user can resize the window to, or zero for no minimum.
    WLSize minimumContentSize;
    /// Maximum client area size the user can resize the window to, or zero for no maximum.
    WLSize maximumContentSize;
    /// Window that owns this window and stays beneath it, or `NULL` for an unowned window.
    WLWindow *_Nullable owner;
    /// Whether, when `owner` is `NULL`, this window dynamically tracks the most recently activated visible non-tool
    /// window as its owner. When that owner closes, ownership transfers to the next most recently activated visible
    /// non-tool window (preferring non-minimised windows), or `NULL`, without destroying this window. Hidden while its
    /// owner is minimised, and shown again when the owner is restored or another window is activated.
    bool followsActiveWindow;
    /// Whether the window has a standard title bar and borders. When `false`, the content area fills the entire window
    /// and invisible border windows handle resizing.
    bool hasFrame;
    /// Whether the user can resize the window.
    bool canResize;
    /// Whether the user can minimise the window.
    bool canMinimize;
    /// Whether the user can maximise the window (only effective when `canResize` is `true`).
    bool canMaximize;
    /// Whether the user can close the window.
    bool canClose;
    /// Whether the window uses a compact tool-window title bar and is omitted from the taskbar.
    bool isToolWindow;
    /// Whether the window stays above all normal windows across all applications.
    bool isTopmost;
    /// Whether the window is opaque (hides content behind it even in unpainted areas).
    bool isOpaque;
    /// Whether an opaque window paints its content area with `backgroundColor` instead of the system window colour.
    bool hasBackgroundColor;
    /// Colour painting an opaque window's content area where the webview doesn't, as `0xRRGGBB`, used only when
    /// `hasBackgroundColor` is `true`.
    uint32_t backgroundColor;
    /// Material drawn behind the window's content, over what `isOpaque` and `backgroundColor` say. Versions of Windows
    /// without it ignore it; ``WLWindowHasBackdrop`` tells whether the window has it.
    WLBackdrop backdrop;
    /// Path to an `.ico` file for the window icon, or `NULL` to use the default system icon. Reloaded when moving to a
    /// monitor with a different DPI scale. If the file cannot be read, the previous icon is kept and a warning is
    /// reported.
    const uint16_t *_Nullable iconPath;
    /// Raw PNG bytes for the window icon (takes precedence over `iconPath`), or `NULL`. Re-decoded and scaled for the
    /// monitor's DPI when moving between screens. If decoding fails, the previous icon is kept and a warning is
    /// reported.
    const uint8_t *_Nullable iconPNG;
    /// Length of `iconPNG` in bytes.
    size_t iconPNGLength;
} WLWindowOptions;

/// Kinds of events emitted by a window.
typedef enum WL_CLOSED {
    /// The user requested to close the window; the window remains open until explicitly destroyed.
    WLWindowCloseRequested,
    /// The content area size changed.
    WLWindowResized,
    /// The window position changed.
    WLWindowMoved,
    /// The window was minimised.
    WLWindowMinimized,
    /// The window was maximised.
    WLWindowMaximized,
    /// The window was restored to its normal state.
    WLWindowRestored,
    /// The window entered full screen. Follows ``WLWindowMaximized`` if the window wasn't maximised.
    WLWindowEnteredFullScreen,
    /// The window left full screen. Follows ``WLWindowRestored`` if the window returned to its normal state.
    WLWindowExitedFullScreen,
    /// The window gained keyboard focus.
    WLWindowFocused,
    /// The window lost keyboard focus.
    WLWindowUnfocused,
    /// The pointer entered the content area.
    WLWindowMouseEntered,
    /// The pointer left the content area.
    WLWindowMouseLeft,
    /// The user activated a menu bar item via mouse, keyboard, or shortcut.
    WLWindowMenuItemChosen,
    /// The user pressed one of the window's hotkeys.
    WLWindowHotkeyPressed,
    /// The window was destroyed. Always the final event; `context` is not used afterwards.
    WLWindowDestroyed,
} WLWindowEventKind;

/// Event data delivered by a window handler.
typedef struct {
    /// Kind of event.
    WLWindowEventKind kind;
    /// New content area size (for ``WLWindowResized``).
    WLSize size;
    /// New top-left frame position (for ``WLWindowMoved``).
    WLPoint position;
    /// Chosen menu item identifier (for ``WLWindowMenuItemChosen``), or pressed hotkey identifier (for
    /// ``WLWindowHotkeyPressed``).
    uint16_t item;
} WLWindowEvent;

/// Callback invoked on the windows thread when a window event occurs.
typedef void (*WLWindowHandler)(void *context, const WLWindowEvent *event);

/// Creates a hidden window and routes its events to `handler`. Size, position, and focus changes are suppressed until
/// ``WLWindowStartReporting`` is called.
///
/// - Returns: Result code. On failure, `*window` is `NULL` and `context` is not used.
WLResult WLWindowCreate(
    const WLWindowOptions *options,
    WLWindowHandler handler,
    void *context,
    WLWindow *_Nullable *_Nonnull window
);

/// Destroys a window and its webview, blocking until destruction completes. Neither may be used afterwards.
void WLWindowDestroy(WLWindow *window);

/// Enables delivery of size, position, and focus change events for `window`.
void WLWindowStartReporting(WLWindow *window);

/// Current geometry metrics of a window, in points.
typedef struct {
    /// Size of the client (content) area.
    WLSize contentSize;
    /// Outer window frame including title bar and borders (or the restored frame if minimised).
    WLRect frame;
    /// Work area of the window's current monitor (excluding the taskbar).
    WLRect screenArea;
    /// Largest content area size that allows the framed window to fit within `screenArea`.
    WLSize largestContentSize;
} WLWindowGeometry;

/// Returns the current geometry metrics for `window`.
WLWindowGeometry WLWindowGetGeometry(WLWindow *window);

/// Returns the underlying Win32 `HWND` for `window`.
void *_Nullable WLWindowGetHandle(WLWindow *window);

/// Returns whether the system draws the backdrop that the window was created with. Doesn't change after creation.
bool WLWindowHasBackdrop(const WLWindow *window);

/// Updates the window's title bar text.
void WLWindowSetTitle(WLWindow *window, const uint16_t *title);

/// Resizes the window's content area while keeping its top-left frame corner fixed. Has no effect in full screen.
void WLWindowSetContentSize(WLWindow *window, WLSize size);

/// Moves the window so its top-left outer frame corner is at `position`. Has no effect in full screen.
void WLWindowSetPosition(WLWindow *window, WLPoint position);

/// Shows the window and activates it.
void WLWindowShow(WLWindow *window);

/// Shows the window (restoring it if minimised), activates it, and attempts to bring the application to the foreground.
void WLWindowActivate(WLWindow *window);

/// Hides the window.
void WLWindowHide(WLWindow *window);

/// Minimises the window if it is visible and has a minimise button.
void WLWindowMinimize(WLWindow *window);

/// Maximises the window if it is visible and has a maximise button. Restores and maximises if currently minimised.
void WLWindowMaximize(WLWindow *window);

/// Restores a minimised window to its previous state (normal, maximised or full screen), takes a window out of full
/// screen, or restores a maximised window to its normal size and position. Has no effect if the window is visible and in
/// none of those states.
void WLWindowRestore(WLWindow *window);

/// Makes the window cover its monitor, without its frame and menu bar, if it is visible and resizable. Restores it first
/// if minimised.
void WLWindowEnterFullScreen(WLWindow *window);

/// Returns a visible window in full screen to its previous state (normal or maximised). Restores it first if minimised.
void WLWindowExitFullScreen(WLWindow *window);

/// Urgency level for requesting user attention on a window.
typedef enum WL_CLOSED {
    /// Stops flashing and clears any attention highlight.
    WLAttentionNone,
    /// Flashes the taskbar button, then leaves it highlighted.
    WLAttentionInformational,
    /// Flashes both the taskbar button and the title bar.
    WLAttentionCritical,
} WLAttention;

/// Requests user attention for `window` (replacing any prior request), or cancels it with ``WLAttentionNone``.
///
/// Owned windows share their top-level owner's taskbar button. Flashing stops automatically when the window is
/// activated or destroyed, and has no effect if the window is already active.
void WLWindowRequestAttention(WLWindow *window, WLAttention attention);

/// Initiates a window drag or title-bar double-click action as if the user clicked the title bar `clicks` times. Only
/// takes effect while the primary mouse button is pressed inside the window.
void WLWindowPressTitleBar(WLWindow *window, int32_t clicks);

// Menu bars

/// Kind of item in a menu or menu bar.
typedef enum WL_CLOSED {
    /// A selectable command item.
    WLMenuItemCommand,
    /// An item that opens a submenu whose items immediately follow it in the flat array.
    WLMenuItemSubmenu,
    /// A horizontal separator line.
    WLMenuItemSeparator,
} WLMenuItemKind;

/// Keyboard shortcut key and modifier flags for a menu item.
typedef struct {
    /// Win32 virtual-key code, or 0 to resolve the key from `character`.
    uint16_t virtualKey;
    /// UTF-16 character used when `virtualKey` is 0, mapped according to the active keyboard layout.
    uint16_t character;
    /// Whether Ctrl is required.
    bool control;
    /// Whether Shift is required.
    bool shift;
    /// Whether Alt is required.
    bool alt;
} WLShortcut;

/// Describes an item in a flattened menu tree. Top-level items appear in order, with each submenu immediately followed
/// by its `count` child items (recursively).
typedef struct {
    /// Item kind.
    WLMenuItemKind kind;
    /// Event identifier from `1` to `0xEFFF` (unused for separators).
    uint16_t identifier;
    /// Display text with `&` marking the mnemonic and `&&` for a literal `&`, or `NULL` for separators.
    const uint16_t *_Nullable title;
    /// Whether the item can be activated.
    bool isEnabled;
    /// Whether the item displays a check mark.
    bool isChecked;
    /// Whether `shortcut` is valid.
    bool hasShortcut;
    /// Keyboard shortcut for the item.
    WLShortcut shortcut;
    /// If `true`, pressing the shortcut triggers the menu item before reaching the webview; if `false`, the shortcut
    /// text is displayed only and key events still go to the page.
    bool interceptsShortcut;
    /// Number of immediate child items following a ``WLMenuItemSubmenu``.
    size_t count;
} WLMenuItem;

/// Replaces the menu bar of `window`, or removes it when `count` is 0.
///
/// The menu bar sits above the content area without changing the content area's size. Frameless windows do not display
/// the menu bar visually, though its keyboard shortcuts remain active. If a menu is currently open, the update is
/// deferred until the menu closes.
void WLWindowSetMenuBar(WLWindow *window, const WLMenuItem *_Nullable items, size_t count);

// Hotkeys

/// A keyboard shortcut without a menu item.
typedef struct {
    /// Identifier reported when the user presses it, from `1` to `0xBFFF`.
    uint16_t identifier;
    /// Keyboard shortcut.
    WLShortcut shortcut;
} WLHotkey;

/// Replaces the hotkeys that `window` takes before the webview while it has the focus, after its menu bar's shortcuts.
void WLWindowSetHotkeys(WLWindow *window, const WLHotkey *_Nullable hotkeys, size_t count);

/// What came of registering a global hotkey.
typedef enum WL_CLOSED {
    /// The system reports its presses.
    WLHotkeyRegistered,
    /// Another application, or the system, has the same keys.
    WLHotkeyTaken,
    /// No key of the keyboard types the shortcut's character without Ctrl and Alt.
    WLHotkeyHasNoKey,
    /// The system refused it for another reason.
    WLHotkeyRefused,
} WLHotkeyOutcome;

/// The result of registering a global hotkey.
typedef struct {
    /// What came of it.
    WLHotkeyOutcome outcome;
    /// The system's error (for ``WLHotkeyTaken`` and ``WLHotkeyRefused``).
    WLResult error;
} WLHotkeyResult;

/// Callback invoked on the windows thread when the user presses a global hotkey, whatever application has the focus.
typedef void (*WLHotkeyHandler)(uint16_t identifier);

/// Registers the process's global hotkeys in place of those registered before, starting the windows thread if it isn't
/// running, and blocks until it's done.
///
/// - Parameters:
///   - hotkeys: The hotkeys, or `NULL` if `count` is 0.
///   - count: Number of hotkeys.
///   - handler: Callback for the presses.
///   - results: Receives the result of each of the `count` hotkeys, or `NULL` if `count` is 0.
void WLRegisterGlobalHotkeys(
    const WLHotkey *_Nullable hotkeys,
    size_t count,
    WLHotkeyHandler handler,
    WLHotkeyResult *_Nullable results
);

// Overlays

/// A native child host window layered in front of a window's webview, populated by the caller on the windows thread.
typedef struct WLOverlay WLOverlay;

/// Lifecycle and message callbacks for an overlay host window. Callbacks are invoked on the windows thread with the
/// caller's `context`; other threads may be blocked waiting on the windows thread during these calls.
typedef struct {
    /// Called once when the overlay is first attached to populate the host `HWND`. The host is already parented and
    /// initially hidden with zero size; its actual size arrives subsequently via `WM_SIZE`.
    void (*fill)(void *context, void *host);
    /// Optional message hook invoked before `DefWindowProcW`, or `NULL`. Return `true` and set `*answer` if the message
    /// was handled.
    bool (*_Nullable message)(
        void *context,
        void *host,
        uint32_t message,
        uintptr_t wParam,
        intptr_t lParam,
        intptr_t *answer
    );
    /// Releases `context` once the overlay is destroyed. May be called on any thread.
    void (*release)(void *context);
} WLOverlayHandlers;

/// Creates an overlay. Its native host window is not created until the overlay is first attached to a window.
WLOverlay *WLOverlayCreate(const WLOverlayHandlers *handlers, void *context);

/// Destroys an overlay and its host window (along with any child controls). Must not be used afterwards.
void WLOverlayDestroy(WLOverlay *overlay);

/// Returns the Win32 `HWND` of the overlay's host window, or `NULL` if it has never been attached.
void *_Nullable WLOverlayGetHandle(const WLOverlay *overlay);

/// Attaches `overlay` in front of `window`'s webview and existing overlays, blocking until it is in place. If the
/// overlay is already attached to another window, it is detached from that window first. If the host window cannot be
/// created, the overlay remains unattached and a warning is reported.
///
/// - Parameters:
///   - frame: Bounds in points relative to the top-left corner of `window`'s content area.
///   - isHidden: Whether the overlay starts hidden until ``WLOverlaySetHidden`` shows it.
void WLWindowAddOverlay(WLWindow *window, WLOverlay *overlay, WLRect frame, bool isHidden);

/// Detaches `overlay` from its current window, blocking until removed. The host window and its contents remain alive
/// until the overlay is destroyed. Destroying a window automatically detaches its overlays in the same way.
void WLOverlayRemove(WLOverlay *overlay);

/// Updates the bounds of an attached overlay in points relative to its window's content area. The position and size are
/// preserved in points across monitor DPI changes.
void WLOverlaySetFrame(WLOverlay *overlay, WLRect frame);

/// Shows or hides an attached overlay.
void WLOverlaySetHidden(WLOverlay *overlay, bool isHidden);

// Status items

/// A notification-area (system tray) icon with an optional menu, attached window, or both.
typedef struct WLStatusItem WLStatusItem;

/// Source format for a status item icon.
typedef enum WL_CLOSED {
    /// No icon image.
    WLIconImageNone,
    /// Path to an `.ico` file, from which Windows selects the closest matching resolution.
    WLIconImageICOFile,
    /// Raw PNG image bytes, scaled proportionally to the tray icon size.
    WLIconImagePNG,
} WLIconImageKind;

/// Icon image data for a status item.
typedef struct {
    /// Image source kind.
    WLIconImageKind kind;
    /// Path to an `.ico` file (when `kind` is ``WLIconImageICOFile``).
    const uint16_t *_Nullable path;
    /// PNG bytes (when `kind` is ``WLIconImagePNG``).
    const uint8_t *_Nullable png;
    /// Length of `png` in bytes.
    size_t pngLength;
} WLIconImage;

/// Kinds of events emitted by a status item.
typedef enum WL_CLOSED {
    /// The user clicked or keyboard-activated the icon of an item that takes clicks (via primary click, or secondary
    /// click when no menu is set).
    WLStatusItemClicked,
    /// The user chose a menu item from the status item's context menu.
    WLStatusItemMenuItemChosen,
    /// The status item was destroyed. Always the final event; `context` is not used afterwards.
    WLStatusItemDestroyed,
} WLStatusItemEventKind;

/// Event data delivered by a status item handler.
typedef struct {
    /// Kind of event.
    WLStatusItemEventKind kind;
    /// Chosen menu item identifier (for ``WLStatusItemMenuItemChosen``).
    uint16_t item;
} WLStatusItemEvent;

/// Callback invoked on the windows thread when a status item event occurs.
typedef void (*WLStatusItemHandler)(void *context, const WLStatusItemEvent *event);

/// Creates a status item. It stays hidden from the notification area until an icon image is set.
///
/// Unless it takes clicks (``WLStatusItemSetTakesClicks``), either primary or secondary clicks open the context menu
/// (if present). When it takes clicks, primary clicks emit ``WLStatusItemClicked`` and secondary clicks open the menu
/// (or emit ``WLStatusItemClicked`` if no menu is set). The icon is automatically re-added if Explorer restarts.
///
/// - Returns: Result code. On failure, `*item` is `NULL` and `context` is not used.
WLResult WLStatusItemCreate(WLStatusItemHandler handler, void *context, WLStatusItem *_Nullable *_Nonnull item);

/// Removes the status item from the notification area and destroys it, blocking until destruction completes. Must not
/// be used afterwards.
void WLStatusItemDestroy(WLStatusItem *item);

/// Sets the status item's default, light-taskbar, and dark-taskbar icons. Passing no valid image removes the icon from
/// the notification area. Icons update automatically when the taskbar theme or DPI changes. If loading a new image
/// fails, the existing icon is kept and a warning is reported.
void WLStatusItemSetIcon(
    WLStatusItem *item,
    const WLIconImage *image,
    const WLIconImage *lightImage,
    const WLIconImage *darkImage
);

/// Sets the hover tooltip text (also used as the accessibility label), or clears it when `toolTip` is `NULL`. Windows
/// truncates tooltips at 127 characters.
void WLStatusItemSetToolTip(WLStatusItem *item, const uint16_t *_Nullable toolTip);

/// Sets or replaces the status item's context menu, or removes it when `count` is 0. Shortcut labels are displayed, but
/// only mnemonic keys are active while the menu is open. If the menu is currently open, the update is deferred until it
/// closes.
void WLStatusItemSetMenu(WLStatusItem *item, const WLMenuItem *_Nullable items, size_t count);

/// Configures whether clicking the status item emits ``WLStatusItemClicked`` rather than opening the menu (affecting
/// click routing).
void WLStatusItemSetTakesClicks(WLStatusItem *item, bool takesClicks);

/// Positions `window` adjacent to the status item's icon inside the monitor's work area, or near the cursor if the
/// icon's screen bounds are unavailable.
void WLStatusItemPlaceWindow(WLStatusItem *item, WLWindow *window);

/// Returns `true` if the cursor is currently over the status item's icon.
bool WLStatusItemContainsPointer(WLStatusItem *item);

// Webviews

/// An opaque handle to a WebView2 instance embedded in a window's content area.
typedef struct WLWebView WLWebView;

/// An intercepted HTTP-like resource request awaiting a response from the application.
typedef struct WLResourceRequest WLResourceRequest;

/// Configuration options for creating a WebView2 instance.
typedef struct {
    /// Directory for WebView2 user data (cookies, local storage, etc.). Only the first webview's folder in the process
    /// takes effect.
    const uint16_t *dataFolder;
    /// URL pattern (supporting `*` wildcards) for requests intercepted via ``WLWebViewResourceRequested``.
    const uint16_t *servedURLs;
    /// Whether the webview paints an opaque background behind transparent page content.
    bool drawsBackground;
    /// Whether that background is `backgroundColor` instead of WebView2's white (when `drawsBackground` is `true`).
    bool hasBackgroundColor;
    /// Colour of the background behind the page, as `0xRRGGBB`, used only when `hasBackgroundColor` is `true`.
    uint32_t backgroundColor;
    /// Whether the user can open the developer tools, with their keyboard shortcuts or the page's context menu.
    bool isInspectable;
} WLWebViewOptions;

/// Kinds of events emitted by a webview.
typedef enum WL_CLOSED {
    /// WebView2 creation failed; `result` holds the error code.
    WLWebViewFailed,
    /// A navigation to `url` from `currentURL` is starting, unless blocked by `allowsNavigation`.
    WLWebViewNavigationStarting,
    /// A new document has begun loading in the main frame.
    WLWebViewContentLoading,
    /// A navigation finished.
    WLWebViewNavigationCompleted,
    /// The page requested opening `url` in a new window (always suppressed).
    WLWebViewNewWindowRequested,
    /// The page posted a bridge message.
    WLWebViewMessageReceived,
    /// The page requested a resource at `url`; respond via ``WLResourceRequestRespond`` or
    /// ``WLResourceRequestAbandon``.
    WLWebViewResourceRequested,
    /// One of the browser's underlying processes exited or became unresponsive.
    WLWebViewProcessFailed,
    /// The webview's current URL changed (to `url`, or `NULL`).
    WLWebViewSourceChanged,
} WLWebViewEventKind;

/// Event data delivered by a webview handler. Only fields relevant to `kind` are populated.
typedef struct {
    /// Kind of event.
    WLWebViewEventKind kind;
    /// Page sequence number passed to ``WLWebViewLoad``.
    uint64_t page;
    /// WebView2 navigation identifier.
    uint64_t navigation;
    /// Associated URL (for messages, this is the sender's origin/URL).
    const uint16_t *_Nullable url;
    /// URL of the current page before a navigation starts.
    const uint16_t *_Nullable currentURL;
    /// Message payload when sent as a plain string.
    const uint16_t *_Nullable text;
    /// Message payload when sent as JSON.
    const uint16_t *_Nullable json;
    /// Paths of the objects that came with a message, as `File` objects passed to `postMessageWithAdditionalObjects`,
    /// in order, `fileCount` of them, each `NULL` for an object without a path, such as an image dragged from a browser;
    /// `NULL` if none came or the WebView2 Runtime predates additional objects.
    const uint16_t *_Nullable const *_Nullable files;
    /// Number of entries in `files`.
    size_t fileCount;
    /// HTTP method for resource requests (e.g. `GET`).
    const uint16_t *_Nullable method;
    /// `Range` header value for resource requests, if present.
    const uint16_t *_Nullable range;
    /// Pending resource request handle; must be completed with ``WLResourceRequestRespond`` or
    /// ``WLResourceRequestAbandon``.
    WLResourceRequest *_Nullable request;
    /// Error code when webview creation fails.
    WLResult result;
    /// Browser status or process failure code.
    int32_t code;
    /// Whether the navigation was permitted.
    bool isAllowed;
    /// Whether the loaded content is WebView2's built-in error page.
    bool isErrorPage;
    /// Whether the navigation succeeded.
    bool isSuccess;
    /// Whether the navigation was cancelled.
    bool isCancelled;
    /// Whether the page's render process exited (rather than the browser process).
    bool isPageLost;
} WLWebViewEvent;

/// Callbacks for a webview, invoked with the caller's `context`.
typedef struct {
    /// Delivers a webview event.
    void (*receive)(void *context, const WLWebViewEvent *event);
    /// Synchronously decides whether navigation to `url` is allowed; WebView2 blocks until this returns.
    bool (*allowsNavigation)(void *context, const uint16_t *url);
    /// Called once the webview is destroyed; `context` is not used afterwards.
    void (*release)(void *context);
} WLWebViewHandlers;

/// Creates a webview inside `window` (at most one per window), destroyed automatically with the window.
///
/// Underlying WebView2 initialisation is asynchronous; calls issued beforehand are queued until creation completes.
WLWebView *_Nullable WLWebViewCreate(
    WLWindow *window,
    const WLWebViewOptions *options,
    const WLWebViewHandlers *handlers,
    void *context
);

/// Starts WebView2 and makes a spare webview in a hidden window, which the next ``WLWebViewCreate`` takes, so that its
/// page is ready sooner. Does nothing if there's already a spare one, or if WebView2 is starting for another webview.
///
/// - Parameter dataFolder: Directory for WebView2 user data, as in ``WLWebViewOptions``.
void WLWebViewPrewarm(const uint16_t *dataFolder);

/// Closes the spare webview, and with it WebView2's processes if there's no other. Does nothing if one was taken.
void WLWebViewReleaseSpare(void);

/// Loads `url` into the webview and tags subsequent events with `page`.
///
/// - Parameter script: JavaScript injected into every frame before the page's own scripts run, or `NULL`.
void WLWebViewLoad(WLWebView *view, const uint16_t *url, const uint16_t *_Nullable script, uint64_t page);

/// Posts a JSON message string to the page.
void WLWebViewPostMessage(WLWebView *view, const uint16_t *json);

/// Callback receiving the JSON result of an executed script, or `NULL` on failure.
typedef void (*WLScriptCompletion)(void *context, const uint16_t *_Nullable json);

/// Executes `script` in the page. `completion` is guaranteed to be called exactly once.
void WLWebViewExecuteScript(WLWebView *view, const uint16_t *script, WLScriptCompletion completion, void *context);

/// Standard editing command executed in a webview.
typedef enum WL_CLOSED {
    WLEditUndo,
    WLEditRedo,
    WLEditCut,
    WLEditCopy,
    WLEditPaste,
    WLEditDelete,
    WLEditSelectAll,
} WLEditCommand;

/// Triggers an editing command as if the user pressed its shortcut (such as Ctrl+C for copy); the page receives the
/// key event and may prevent the default action.
void WLWebViewPerformEdit(WLWebView *view, WLEditCommand command);

/// Hides or shows the webview, leaving its parent window as it is; while hidden, the parent window's background shows
/// in its place and Chromium throttles the page's rendering and some of its tasks.
void WLWebViewSetHidden(WLWebView *view, bool isHidden);

/// Sends a response for an intercepted resource request. The request handle must not be used afterwards.
///
/// - Parameter headers: CRLF-separated HTTP header lines (`Name: Value`).
void WLResourceRequestRespond(
    WLResourceRequest *request,
    int32_t status,
    const uint16_t *reason,
    const uint16_t *headers,
    const uint8_t *_Nullable body,
    size_t count
);

/// Abandons an intercepted resource request, letting the browser handle it. The request handle must not be used
/// afterwards.
void WLResourceRequestAbandon(WLResourceRequest *request);

// Dialogs

/// An opaque handle to a native file open or save dialog.
typedef struct WLFileDialog WLFileDialog;

/// A file-type filter entry shown in a file dialog.
typedef struct {
    /// Display name shown in the file-type dropdown.
    const uint16_t *name;
    /// Semicolon-separated filename patterns (e.g. `*.png;*.jpg`).
    const uint16_t *pattern;
} WLFileType;

/// Configuration options for creating a file dialog.
typedef struct {
    /// Whether the dialog saves a file rather than opening files or directories.
    bool isSaving;
    /// Whether the dialog selects directories instead of files.
    bool choosesDirectories;
    /// Whether multiple items may be selected when opening.
    bool allowsMultipleSelection;
    /// Whether hidden files are displayed.
    bool showsHidden;
    /// Whether selecting a shortcut resolves to its target.
    bool followsLinks;
    /// Whether selected items are added to the system's recent documents list.
    bool addsToRecent;
    /// Whether saved filenames must match one of the listed extensions.
    bool isStrictAboutFileTypes;
    /// Custom dialog title, or `NULL` for the system default.
    const uint16_t *_Nullable title;
    /// Custom confirm button label, or `NULL` for the system default.
    const uint16_t *_Nullable buttonLabel;
    /// Initial directory path, or `NULL` for the system default.
    const uint16_t *_Nullable folder;
    /// Pre-filled filename when saving, or `NULL`.
    const uint16_t *_Nullable fileName;
    /// Custom label next to the filename input, or `NULL` for the system default.
    const uint16_t *_Nullable fileNameLabel;
    /// Default extension appended when saving without an extension, or `NULL`.
    const uint16_t *_Nullable defaultExtension;
    /// 16-byte GUID used by Windows to persist dialog state (size, folder), or `NULL`.
    const uint8_t *_Nullable identifier;
    /// Array of file-type filters.
    const WLFileType *_Nullable fileTypes;
    /// Number of entries in `fileTypes`.
    size_t fileTypeCount;
} WLFileDialogOptions;

/// Creates a hidden file dialog. Must be released with ``WLFileDialogRelease``.
WLResult WLFileDialogCreate(const WLFileDialogOptions *options, WLFileDialog *_Nullable *_Nonnull dialog);

/// Callback receiving selected paths (`count` is 0 if cancelled or on failure, as indicated by `result`).
typedef void (*WLFileDialogCompletion)(
    void *context,
    WLResult result,
    const uint16_t *_Nonnull const *_Nonnull paths,
    size_t count
);

/// Displays `dialog` over `owner` (or standalone if `NULL`). `completion` is guaranteed to be called exactly once.
void WLFileDialogShow(
    WLFileDialog *dialog,
    WLWindow *_Nullable owner,
    WLFileDialogCompletion completion,
    void *context
);

/// Programmatically cancels a shown file dialog.
void WLFileDialogCancel(WLFileDialog *dialog);

/// Releases a file dialog (destruction completes once it is no longer shown).
void WLFileDialogRelease(WLFileDialog *dialog);

// Printing

/// Page orientation for printing.
typedef enum WL_CLOSED {
    /// Printer's default orientation.
    WLPrintOrientationDefault,
    WLPrintOrientationPortrait,
    WLPrintOrientationLandscape,
} WLPrintOrientation;

/// Duplex (double-sided) printing mode.
typedef enum WL_CLOSED {
    /// Printer's default duplex mode.
    WLPrintDuplexDefault,
    WLPrintDuplexOneSided,
    /// Double-sided, flipping along the long edge.
    WLPrintDuplexLongEdge,
    /// Double-sided, flipping along the short edge.
    WLPrintDuplexShortEdge,
} WLPrintDuplex;

/// Colour mode for printing.
typedef enum WL_CLOSED {
    /// Printer's default colour mode.
    WLPrintColorDefault,
    WLPrintColorColor,
    WLPrintColorGrayscale,
} WLPrintColor;

/// Print configuration returned by a print dialog or passed to silent print / PDF export.
typedef struct {
    /// Target printer name, or `NULL` for the default printer.
    const uint16_t *_Nullable printerName;
    /// Page range expression (e.g. `1-3,5`), or `NULL` for all pages.
    const uint16_t *_Nullable pageRanges;
    /// Number of copies (1 or greater).
    int32_t copies;
    /// Whether multi-copy prints are collated.
    bool collates;
    WLPrintOrientation orientation;
    WLPrintDuplex duplex;
    WLPrintColor color;
    /// Paper size in inches (portrait dimensions), or 0 for the printer's default.
    double paperWidth;
    double paperHeight;
    /// Content scale factor (`0.1` to `2.0`).
    double scaleFactor;
    /// Whether CSS backgrounds are printed.
    bool printsBackgrounds;
    /// Whether the browser adds headers and footers (title, URL, date, page number).
    bool printsHeaderAndFooter;
} WLPrintSettings;

/// An opaque handle to a native `PrintDlgEx` print dialog.
typedef struct WLPrintDialog WLPrintDialog;

/// Creates a hidden print dialog defaulting to the system default printer and `orientation`. Must be released with
/// ``WLPrintDialogRelease``.
WLPrintDialog *WLPrintDialogCreate(WLPrintOrientation orientation);

/// Callback receiving the chosen print settings, or `NULL` if cancelled or failed (check `result`).
typedef void (*WLPrintDialogCompletion)(void *context, WLResult result, const WLPrintSettings *_Nullable settings);

/// Displays `dialog` over `owner` (required). `completion` is guaranteed to be called exactly once; returned settings
/// default to a scale factor of `1.0` with backgrounds and headers/footers disabled.
void WLPrintDialogShow(WLPrintDialog *dialog, WLWindow *owner, WLPrintDialogCompletion completion, void *context);

/// Programmatically cancels a shown print dialog.
void WLPrintDialogCancel(WLPrintDialog *dialog);

/// Releases a print dialog (destruction completes once it is no longer shown).
void WLPrintDialogRelease(WLPrintDialog *dialog);

/// Outcome of a print or PDF export operation.
typedef enum WL_CLOSED {
    WLPrintSucceeded,
    /// The printer was not found, is offline, or is in an error state.
    WLPrintPrinterUnavailable,
    WLPrintFailed,
} WLPrintStatus;

/// Callback receiving the print outcome and underlying browser `HRESULT`.
typedef void (*WLPrintCompletion)(void *context, WLResult result, WLPrintStatus status);

/// Prints the webview's current page silently with `settings`. `completion` is guaranteed to be called exactly once.
void WLWebViewPrint(WLWebView *view, const WLPrintSettings *settings, WLPrintCompletion completion, void *context);

/// Exports the webview's current page to a PDF file at `path`. `completion` is guaranteed to be called exactly once
/// with ``WLPrintSucceeded`` or ``WLPrintFailed``.
void WLWebViewPrintToPDF(
    WLWebView *view,
    const uint16_t *path,
    const WLPrintSettings *settings,
    WLPrintCompletion completion,
    void *context
);

// Modal dialogs

/// A custom modal dialog with text fields and buttons that blocks only its owner window.
///
/// Implemented as a modeless Win32 system dialog (created from an empty in-memory template) handled on the windows
/// thread so it never blocks a thread's message loop. While open, the owner window is disabled. The bold heading sits
/// above the message and labelled input fields, with action buttons right-aligned along the bottom (primary button last,
/// matching other platforms). The dialog's window caption uses the owner's title, falling back to `title` if the owner
/// has none.
///
/// Control IDs for `GetDlgItem` are `WLModalDialogButtonID + index`, `WLModalDialogFieldID + index`, and
/// `WLModalDialogFieldTitleID + index`.
typedef struct WLModalDialog WLModalDialog;

/// Base control ID for modal dialog buttons.
#define WLModalDialogButtonID 100
/// Base control ID for modal dialog text fields.
#define WLModalDialogFieldID 200
/// Base control ID for modal dialog field title labels.
#define WLModalDialogFieldTitleID 300

/// Configuration for a text field inside a modal dialog.
typedef struct {
    /// Label displayed above the field, or empty for none.
    const uint16_t *title;
    /// Initial text value.
    const uint16_t *initialValue;
    /// Whether characters are masked (e.g. for passwords).
    bool hidesCharacters;
} WLModalDialogField;

/// Configuration options for creating a modal dialog.
typedef struct {
    /// Bold heading text.
    const uint16_t *title;
    /// Body text below the heading (may be empty).
    const uint16_t *message;
    /// Array of text fields in display order.
    const WLModalDialogField *_Nullable fields;
    size_t fieldCount;
    /// Button labels in display order (at least one; the last is the primary Return-key button).
    const uint16_t *_Nonnull const *_Nonnull buttons;
    size_t buttonCount;
    /// Index of the button triggered by Escape and the close button, or `-1` to disable both.
    int32_t cancelIndex;
} WLModalDialogOptions;

/// Creates a hidden modal dialog. Must be released with ``WLModalDialogRelease``.
WLModalDialog *WLModalDialogCreate(const WLModalDialogOptions *options);

/// Callback invoked when a modal dialog finishes: `button` is the chosen button index (or `-1` if dismissed), followed
/// by the field values in display order.
typedef void (*WLModalDialogCompletion)(
    void *context,
    int32_t button,
    const uint16_t *_Nonnull const *_Nonnull texts,
    size_t count
);

/// Displays `dialog` over `owner` (restoring `owner` first if minimised) and returns immediately. `completion` is
/// guaranteed to be called once on the windows thread.
void WLModalDialogShow(WLModalDialog *dialog, WLWindow *owner, WLModalDialogCompletion completion, void *context);

/// Callback receiving a modal dialog's field texts.
typedef void (*WLModalDialogTextsReceiver)(void *context, const uint16_t *_Nonnull const *_Nonnull texts, size_t count);

/// Programmatically dismisses `dialog` without choosing a button and blocks until dismissed. `receive` is invoked
/// before this function returns with the current field texts (or initial values if never shown), unless the windows
/// thread has exited. ``WLModalDialogShow``'s completion is also called with button `-1`.
void WLModalDialogDismiss(WLModalDialog *dialog, WLModalDialogTextsReceiver receive, void *context);

/// Returns the dialog's Win32 `HWND` while shown, or `NULL`.
void *_Nullable WLModalDialogWindow(WLModalDialog *dialog);

/// Releases a modal dialog, dismissing it if still shown.
void WLModalDialogRelease(WLModalDialog *dialog);

/// Callback receiving the user's answer (`true` for Yes/Accept).
typedef void (*WLMessageCompletion)(void *context, bool isAccepted);

/// Shows an error alert with an OK button, or a Yes/No confirmation prompt when `isQuestion` is `true`. `completion` is
/// guaranteed to be called once.
void WLShowError(
    const uint16_t *message,
    const uint16_t *title,
    bool isQuestion,
    WLMessageCompletion completion,
    void *context
);

/// Opens `url` in the user's default browser or mail client.
void WLOpenURL(const uint16_t *url);

/// Returns whether the process runs from an MSIX package, whose manifest declares what the application would otherwise
/// register: what it writes in the registry is private to it. Safe to call from any thread.
bool WLIsPackaged(void);

/// Tells the shell that the registered file associations changed, so that it reads them again. Safe to call from any
/// thread.
void WLNotifyFileAssociationsChanged(void);

// Theme

/// Callback invoked on the windows thread when the system announces a change of its colours: a switch between light
/// and dark mode, or a change of the accent colour.
typedef void (*WLAppThemeHandler)(void);

/// Returns `true` if Windows is configured to use a dark theme for applications (`AppsUseLightTheme` is 0), which can
/// differ from the taskbar's. Safe to call from any thread.
bool WLIsAppThemeDark(void);

/// Calls `handler` on the windows thread whenever the system announces a change of its colours, starting the thread if
/// it isn't running.
///
/// The announcements reach a hidden top-level window of the windows thread, which is never shown. May be called at most
/// once per process.
///
/// - Parameter handler: Callback invoked for each announcement; read ``WLIsAppThemeDark`` for the theme it brings.
/// - Returns: Result code. On failure, `handler` is never called.
WLResult WLObserveAppTheme(WLAppThemeHandler handler);

// Sharing

/// An opaque handle to a use of the system's share window.
typedef struct WLShareSheet WLShareSheet;

/// What to share. Without files, `text` or `link` must be given.
typedef struct {
    /// Title of the content, which the system requires, although its share window may not show it.
    const uint16_t *title;
    /// Plain text, or `NULL`.
    const uint16_t *_Nullable text;
    /// Address of a web page, or `NULL`.
    const uint16_t *_Nullable link;
    /// Absolute paths of files, with backslashes, or `NULL` if `fileCount` is `0`.
    const uint16_t *_Nonnull const *_Nullable files;
    size_t fileCount;
} WLShareContent;

/// Returns whether the system has a share window that tells when the user dismisses it, which Windows 10 has from
/// version 2004. Starts the windows thread if it isn't running.
bool WLShareIsSupported(void);

/// Creates a share sheet with a copy of `content`. Must be released with ``WLShareSheetRelease``.
WLShareSheet *WLShareSheetCreate(const WLShareContent *content);

/// Callback receiving how the share window ended: success once the user chooses an application, or
/// `HRESULT_FROM_WIN32(ERROR_CANCELLED)` if they dismiss it or ``WLShareSheetCancel`` is called.
typedef void (*WLShareCompletion)(void *context, WLResult result);

/// Shows the share window over `owner`, restoring it if it's minimised. May be called once per share sheet.
/// `completion` is guaranteed to be called exactly once.
void WLShareSheetShow(WLShareSheet *sheet, WLWindow *owner, WLShareCompletion completion, void *context);

/// Stops waiting for the user's choice. The system has no function to dismiss the share window, which stays until the
/// user does.
void WLShareSheetCancel(WLShareSheet *sheet);

/// Releases a share sheet (destruction completes once it is no longer shown).
void WLShareSheetRelease(WLShareSheet *sheet);

// Toast notifications

/// Shows the toast that `xml` describes, replacing the one with the same `tag` and `group`. Safe to call from any
/// thread.
///
/// - Parameters:
///   - appID: The application's identifier, registered under `HKEY_CURRENT_USER\Software\Classes\AppUserModelId`, or
///     `NULL` for that of the MSIX package from which it runs, in this function and in the others about toasts.
///   - xml: The toast's content, of at most 5 KB.
///   - tag: The toast's identifier within `group`, of at most 16 characters.
///   - group: The group's identifier, of at most 16 characters.
WLResult WLShowToast(
    const uint16_t *_Nullable appID,
    const uint16_t *xml,
    const uint16_t *tag,
    const uint16_t *group
);

/// Removes the toast with `tag` and `group` from the screen and the notification centre. Safe to call from any thread.
WLResult WLRemoveToast(const uint16_t *_Nullable appID, const uint16_t *tag, const uint16_t *group);

/// Removes all the toasts of the application `appID` from the screen and the notification centre. Safe to call from any
/// thread.
WLResult WLRemoveAllToasts(const uint16_t *_Nullable appID);

/// Reads whether the user and the system's policies let the application `appID` show toasts. Safe to call from any
/// thread.
WLResult WLGetToastsEnabled(const uint16_t *_Nullable appID, bool *isEnabled);

/// Callback invoked on the windows thread when the user clicks a toast or one of its buttons, with the argument that
/// the toast's XML gives to what was clicked.
typedef void (*WLToastClickHandler)(const uint16_t *argument);

/// Calls `handler` for each click on the application's toasts, starting the windows thread if it isn't running.
///
/// Windows calls the COM class `activatorID`, which the registry, or the package's manifest, must give to the
/// application's toasts. May succeed at most once per process.
///
/// - Parameters:
///   - activatorID: The class's identifier, in braces.
///   - handler: Callback receiving each click.
WLResult WLObserveToastClicks(const uint16_t *activatorID, WLToastClickHandler handler);

// Single-instance coordination

/// Callback invoked on the windows thread when a later instance sends a message. The sending instance blocks until
/// this callback returns.
typedef void (*WLInstanceMessageHandler)(const uint16_t *message);

/// Claims the first-instance role for the application identified by `name` within the current user session, routing
/// subsequent instances' messages to `handler`.
///
/// Instances coordinate via a session mutex (`Local\<name>.SwiftDuet`, held until exit) and a hidden message-only
/// window titled `name`. May be called at most once per process.
///
/// - Parameters:
///   - name: Unique application identifier (such as a reverse-DNS string).
///   - handler: Callback receiving messages from subsequent instances if this process is the first.
///   - isFirst: Set to `true` if this process claimed the first-instance role.
/// - Returns: Result code. On failure, this process is not registered as the first instance.
WLResult WLClaimInstance(const uint16_t *name, WLInstanceMessageHandler handler, bool *isFirst);

/// Sends `message` to the running first instance of `name`, allows it to take the foreground, and blocks until the
/// message is processed. Safe to call from any thread.
///
/// - Parameters:
///   - name: Application identifier claimed by the first instance.
///   - message: Message string to send.
///   - timeout: Maximum wait time in milliseconds for the first instance's window to appear and process the message.
/// - Returns: Result code; `HRESULT_FROM_WIN32(ERROR_TIMEOUT)` if the first instance's window did not appear in time.
WLResult WLSendToFirstInstance(const uint16_t *name, const uint16_t *message, uint32_t timeout);

// Files

/// Resolves the canonical final path of an existing file or directory (following symlinks, junctions, and mapped
/// drives, e.g. `\\?\C:\Users` or `\\?\UNC\server\share`) into `buffer`. Safe to call from any thread.
///
/// - Returns: Characters written (excluding null terminator), required capacity (including null terminator) if `buffer`
///   is too small, or `0` if the path cannot be opened.
size_t WLFinalPath(const uint16_t *path, uint16_t *buffer, size_t capacity);

// Clipboard

/// Clipboard data format supported by the layer.
typedef enum WL_CLOSED {
    /// UTF-16 text (`CF_UNICODETEXT`), including its null terminator.
    WLClipboardText,
    /// PNG image bytes (read from the `PNG` clipboard format, or converted from `CF_DIBV5` / `CF_DIB`).
    WLClipboardImage,
    /// File paths (`CF_HDROP`), null-separated and terminated by an extra null.
    WLClipboardFiles,
} WLClipboardKind;

/// Callback receiving clipboard data read by ``WLClipboardRead``. The buffer remains valid until the callback returns.
typedef void (*WLClipboardHandler)(void *context, WLClipboardKind kind, const void *bytes, size_t length);

/// Reads file paths if present on the clipboard, or otherwise data of `kind`, and delivers it to `handler` on the
/// calling thread. Retries briefly on the windows thread if another application currently holds the clipboard lock.
///
/// 32-bit bitmaps whose alpha channel is entirely zero are treated as opaque.
///
/// - Returns: Result code; `S_FALSE` if neither format is available (in which case `handler` is not called).
WLResult WLClipboardRead(WLClipboardKind kind, WLClipboardHandler handler, void *context);

/// Replaces the clipboard contents with `bytes` encoded according to `kind`.
///
/// Images are written both as raw `PNG` and as a 32-bit non-premultiplied `CF_DIBV5` bitmap. Files are written with a
/// copy `Preferred DropEffect` for Explorer. If encoding fails or the clipboard cannot be opened, the existing contents
/// are preserved and a warning is reported.
void WLClipboardWrite(WLClipboardKind kind, const void *bytes, size_t length);

/// Empties the clipboard, reporting a warning on failure.
void WLClipboardClear(void);

// Registry

/// Registry value types supported by the layer, matching Win32 `REG_*` constants.
typedef enum WL_CLOSED {
    /// `REG_SZ`: null-terminated string.
    WLRegistryString = 1,
    /// `REG_EXPAND_SZ`: string containing unexpanded environment variables (e.g. `%USERPROFILE%`).
    WLRegistryExpandableString = 2,
    /// `REG_BINARY`: arbitrary binary data.
    WLRegistryBinary = 3,
    /// `REG_DWORD`: little-endian 32-bit unsigned integer.
    WLRegistryDword = 4,
    /// `REG_MULTI_SZ`: null-separated strings terminated by an extra null.
    WLRegistryMultiString = 7,
    /// `REG_QWORD`: little-endian 64-bit unsigned integer.
    WLRegistryQword = 11,
} WLRegistryType;

/// Callback receiving a registry value. `name` and `bytes` remain valid until the callback returns.
typedef void (*WLRegistryValueHandler)(
    void *context,
    const uint16_t *name,
    WLRegistryType type,
    const void *bytes,
    size_t length
);

/// Enumerates all values of supported ``WLRegistryType``s under `HKEY_CURRENT_USER\<path>`, invoking `handler` on the
/// calling thread. Safe to call from any thread.
///
/// - Returns: Result code; `HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)` if the key does not exist.
WLResult WLReadRegistryValues(const uint16_t *path, WLRegistryValueHandler handler, void *context);

/// Writes a value under `HKEY_CURRENT_USER\<path>`, creating any missing parent keys. Safe to call from any thread.
WLResult WLWriteRegistryValue(
    const uint16_t *path,
    const uint16_t *name,
    WLRegistryType type,
    const void *_Nullable bytes,
    size_t length
);

/// Deletes a value under `HKEY_CURRENT_USER\<path>`. Succeeds if the key or value does not exist. Safe to call from
/// any thread.
WLResult WLDeleteRegistryValue(const uint16_t *path, const uint16_t *name);

/// Returns whether the value `name` of `HKEY_CLASSES_ROOT\<path>`, which merges the user's classes with the machine's,
/// is a string that isn't empty. Safe to call from any thread.
bool WLHasClassText(const uint16_t *path, const uint16_t *name);

// Credentials

/// Maximum credential secret size in bytes (`CRED_MAX_CREDENTIAL_BLOB_SIZE`).
#define WL_CREDENTIAL_MAX_SIZE 2560

/// Reads the secret of the generic credential (`CRED_TYPE_GENERIC`) named `target` into `bytes` (must hold at least
/// ``WL_CREDENTIAL_MAX_SIZE`` bytes) and writes its byte length to `length`. Safe to call from any thread.
///
/// - Returns: Result code; `HRESULT_FROM_WIN32(ERROR_NOT_FOUND)` if no matching credential exists.
WLResult WLReadCredential(const uint16_t *target, void *bytes, size_t *length);

/// Stores or replaces the generic credential named `target` with local-machine persistence (`CRED_PERSIST_LOCAL_MACHINE`,
/// available across logon sessions for this user on this machine). Safe to call from any thread.
///
/// - Returns: Result code; `E_INVALIDARG` if `length` exceeds ``WL_CREDENTIAL_MAX_SIZE``.
WLResult WLWriteCredential(const uint16_t *target, const void *_Nullable bytes, size_t length);

/// Deletes the generic credential named `target`. Succeeds if the credential does not exist. Safe to call from any
/// thread.
WLResult WLDeleteCredential(const uint16_t *target);

/// Callback receiving a credential target name, valid until the callback returns.
typedef void (*WLCredentialNameHandler)(void *context, const uint16_t *name);

/// Enumerates generic credentials matching `filter` (a prefix followed by `*`), invoking `handler` on the calling
/// thread. Safe to call from any thread.
///
/// - Returns: Result code. Matching zero credentials is not an error.
WLResult WLListCredentials(const uint16_t *filter, WLCredentialNameHandler handler, void *context);

#pragma clang assume_nonnull end

#endif
