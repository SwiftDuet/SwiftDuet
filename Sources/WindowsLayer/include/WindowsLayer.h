// What SwiftDuet needs from Windows: its windows and their menu bars, WebView2's webviews, the overlays in front of
// them, its dialogs, and the thread they live on.
//
// The layer is in C, the language of Win32's and WebView2's headers, which only its own files include. SwiftDuet's
// Platforms/Win32 and Platforms/WebView2 use it directly.
//
// Windows belong to the thread that creates them, which must handle their messages. Here they all belong to a thread of
// the layer's, the windows' thread, and so do the webviews and the dialogs. The system's own loops, such as while the
// user moves a window or a dialog is open, hold that thread, and no other.
//
// The functions can be called from any thread. Those that answer something wait for the windows' thread. The others
// leave the work to it and return at once; it's done in the order of the calls, so an answer takes into account what was
// asked before. The handlers are called on the windows' thread. They mustn't wait for another thread, which may be
// waiting for this one.
//
// Texts are in UTF-16 and end with a zero. Those that a function receives are copied, and those that a handler receives
// last until it returns. Lengths are in points, of which each screen has its own number of pixels.

#ifndef WINDOWSLAYER_H
#define WINDOWSLAYER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#pragma clang assume_nonnull begin

/// Marks an enumeration whose cases Swift can list.
#define WL_CLOSED __attribute__((enum_extensibility(closed)))

/// The result of a call to the system, like Windows's `HRESULT`: negative if it failed.
typedef int32_t WLResult;

/// A width and a height, in points.
typedef struct {
    double width;
    double height;
} WLSize;

/// A point, measured from the top-left corner of the main screen.
typedef struct {
    double x;
    double y;
} WLPoint;

/// A rectangle.
typedef struct {
    WLPoint origin;
    WLSize size;
} WLRect;

// The thread

/// Starts the windows' thread, if it isn't running. What creates something starts it too.
///
/// Each process starts it once at most: after ``WLStop``, nothing else is done.
WLResult WLStart(void);

/// Closes everything that is open and ends the windows' thread, as the process is about to exit.
///
/// It waits for the thread a few seconds at most. It mustn't be called on the windows' thread.
void WLStop(void);

/// How serious a problem is.
typedef enum WL_CLOSED {
    WLProblemDebug,
    WLProblemWarning,
} WLProblemLevel;

/// Sets the function that receives the problems of what is done after a function returns. It's called on any thread.
void WLSetProblemHandler(void (*_Nullable handler)(WLProblemLevel level, const uint16_t *message));

/// Writes the system's description of a result in `buffer`.
///
/// - Returns: The number of characters written, without the zero at the end; none if the system has no description.
size_t WLDescribe(WLResult result, uint16_t *buffer, size_t capacity);

// Windows

/// A window.
typedef struct WLWindow WLWindow;

/// What a window is like. Except for its title and size, it doesn't change.
typedef struct {
    /// The title bar's text.
    const uint16_t *title;
    /// The size of the content area.
    WLSize contentSize;
    /// The smallest size that the user can give the content area, or zero for no minimum.
    WLSize minimumContentSize;
    /// The largest size that the user can give the content area, or zero for no maximum.
    WLSize maximumContentSize;
    /// The window that this one is always above, if any.
    WLWindow *_Nullable owner;
    /// Whether, without an owner of its own, its owner is the window activated last among the others that are shown
    /// and aren't tool windows, and changes when another is activated. When that window ends, the one activated last
    /// among the rest becomes the owner, preferring one that isn't minimised, or none, and it isn't destroyed with it.
    /// It's hidden while its owner is minimised, and shown again when its owner is restored or another is activated.
    bool followsActiveWindow;
    /// Whether it has a title bar and borders. Without them, the content area fills the window, and the user resizes it
    /// by its edges.
    bool hasFrame;
    /// Whether the user can resize it.
    bool canResize;
    /// Whether the user can minimise it.
    bool canMinimize;
    /// Whether the user can maximise it, which they can only if they can resize it.
    bool canMaximize;
    /// Whether the user can close it.
    bool canClose;
    /// Whether it has the small title bar of a tool window, and no button in the taskbar.
    bool isToolWindow;
    /// Whether it's above the ordinary windows of every application.
    bool isTopmost;
    /// Whether it hides what is behind it even where nothing is drawn.
    bool isOpaque;
    /// The path of the file of its icon, an `.ico`, or `NULL` for the system's. The icon is read again when the window
    /// moves to a screen of another scale. A file that can't be read leaves the window with the icon it had, and a
    /// warning is reported.
    const uint16_t *_Nullable iconPath;
    /// The bytes of a PNG image that is its icon, which is used instead of the file's, or `NULL`. The image is drawn
    /// again, in the size that the screen needs, when the window moves to a screen of another scale. Bytes that aren't
    /// a PNG image leave the window with the icon it had, and a warning is reported.
    const uint8_t *_Nullable iconPNG;
    /// The number of bytes of the image.
    size_t iconPNGLength;
} WLWindowOptions;

/// What happened to a window.
typedef enum WL_CLOSED {
    /// The user asked to close it. It's still open.
    WLWindowCloseRequested,
    /// The size of its content area changed.
    WLWindowResized,
    /// It moved.
    WLWindowMoved,
    /// It was minimised.
    WLWindowMinimized,
    /// It was maximised.
    WLWindowMaximized,
    /// It's no longer minimised or maximised.
    WLWindowRestored,
    /// It gained the keyboard's focus.
    WLWindowFocused,
    /// It lost the keyboard's focus.
    WLWindowUnfocused,
    /// The mouse entered its content area.
    WLWindowMouseEntered,
    /// The mouse left its content area.
    WLWindowMouseLeft,
    /// The user chose an item of its menu bar, with the mouse, the keyboard or the item's shortcut.
    WLWindowMenuItemChosen,
    /// It no longer exists. It's always the last event: the context isn't used afterwards.
    WLWindowDestroyed,
} WLWindowEventKind;

/// An event of a window.
typedef struct {
    /// What happened.
    WLWindowEventKind kind;
    /// The size of the content area, if it changed.
    WLSize size;
    /// The position, if the window moved.
    WLPoint position;
    /// The identifier of the item of the menu bar, if one was chosen.
    uint16_t item;
} WLWindowEvent;

/// Receives the events of a window, with the context given with it.
typedef void (*WLWindowHandler)(void *context, const WLWindowEvent *event);

/// Creates a hidden window, whose events go to `handler`. Until ``WLWindowStartReporting``, no change of its size,
/// position or focus is an event.
///
/// - Returns: The result. If it's a failure, there's no window, and the context isn't used.
WLResult WLWindowCreate(
    const WLWindowOptions *options,
    WLWindowHandler handler,
    void *context,
    WLWindow *_Nullable *_Nonnull window
);

/// Destroys a window and its webview, and waits until they no longer exist. Neither can be used afterwards.
void WLWindowDestroy(WLWindow *window);

/// Makes every change from now on an event.
void WLWindowStartReporting(WLWindow *window);

/// Where a window is.
typedef struct {
    /// The size of the content area.
    WLSize contentSize;
    /// The whole window, with its title bar and borders. If it's minimised, where it goes back to.
    WLRect frame;
    /// The area of its screen that the taskbar leaves.
    WLRect screenArea;
    /// The size of the content area with which the window would fill that area.
    WLSize largestContentSize;
} WLWindowGeometry;

/// Answers where a window is.
WLWindowGeometry WLWindowGetGeometry(WLWindow *window);

/// Answers Win32's handle of a window.
void *_Nullable WLWindowGetHandle(WLWindow *window);

/// Sets the title bar's text.
void WLWindowSetTitle(WLWindow *window, const uint16_t *title);

/// Resizes the content area, keeping the window's top-left corner in place.
void WLWindowSetContentSize(WLWindow *window, WLSize size);

/// Moves the top-left corner, including the frame.
void WLWindowSetPosition(WLWindow *window, WLPoint position);

/// Shows a window and makes it the active one.
void WLWindowShow(WLWindow *window);

/// Shows a window, even if it's minimised, makes it the active one, and brings the application to the front, if the
/// system allows it.
void WLWindowActivate(WLWindow *window);

/// Hides a window.
void WLWindowHide(WLWindow *window);

/// Minimises a window, if it's shown and has a button to minimise it.
void WLWindowMinimize(WLWindow *window);

/// Maximises a window, if it's shown and has a button to maximise it. A minimised window comes back maximised.
void WLWindowMaximize(WLWindow *window);

/// Brings back a minimised window as it was before, maximised or not, or gives a maximised window its earlier size and
/// place. A window that is shown and neither stays as it is.
void WLWindowRestore(WLWindow *window);

/// How insistently a window asks for the user's attention.
typedef enum WL_CLOSED {
    /// It stops asking.
    WLAttentionNone,
    /// The button in the taskbar that stands for it flashes, then stays highlighted.
    WLAttentionInformational,
    /// Its title bar flashes too.
    WLAttentionCritical,
} WLAttention;

/// Asks for the user's attention, replacing the window's last request, or stops asking.
///
/// A window that is owned has no button in the taskbar: the button of the owner at the top of its owners stands for
/// it. The request ends when the window is activated or ends, and, for each window that flashes, when that window is
/// activated. Nothing happens while the window is the active one.
void WLWindowRequestAttention(WLWindow *window, WLAttention attention);

/// Does what pressing a window's title bar, with one or two clicks, does, if the user is pressing the window.
void WLWindowPressTitleBar(WLWindow *window, int32_t clicks);

// Menu bars

/// What an item of a menu bar is.
typedef enum WL_CLOSED {
    /// An item that the user chooses.
    WLMenuItemCommand,
    /// An item that opens a menu, whose items follow it.
    WLMenuItemSubmenu,
    /// A line between items.
    WLMenuItemSeparator,
} WLMenuItemKind;

/// A key, and the modifiers held with it, that chooses an item of a menu bar.
typedef struct {
    /// The virtual key, or zero if it's the key that types `character`.
    uint16_t virtualKey;
    /// The character, in UTF-16, of the key, when there's no virtual key. The keyboard's layout says which key it is.
    uint16_t character;
    /// Whether Ctrl is held.
    bool control;
    /// Whether Shift is held.
    bool shift;
    /// Whether Alt is held.
    bool alt;
} WLShortcut;

/// An item of a menu bar. A menu bar is given as its items in order: the menus along it, each followed by its items,
/// and each submenu by its own.
typedef struct {
    /// What it is.
    WLMenuItemKind kind;
    /// What identifies it in its events, from 1 to 0xEFFF. A separator has none.
    uint16_t identifier;
    /// The text, in which `&` marks the mnemonic and `&&` is an `&`, or `NULL` for a separator.
    const uint16_t *_Nullable title;
    /// Whether the user can choose it.
    bool isEnabled;
    /// Whether it has a check mark.
    bool isChecked;
    /// Whether it has a shortcut.
    bool hasShortcut;
    /// The shortcut, if it has one.
    WLShortcut shortcut;
    /// Whether pressing the shortcut chooses the item, before the page receives the key. Otherwise, the shortcut is
    /// only shown, and the key reaches the page.
    bool interceptsShortcut;
    /// The number of items of a submenu, which follow it.
    size_t count;
} WLMenuItem;

/// Gives a window a menu bar, which replaces the one it had, or takes it away if there are no items.
///
/// The menu bar is below the title bar, and the content area keeps its size. A window without a frame doesn't show it,
/// but its shortcuts work. While one of the window's menus is open, the new menu bar waits for it to close.
void WLWindowSetMenuBar(WLWindow *window, const WLMenuItem *_Nullable items, size_t count);

// Overlays

/// A window in front of a window's webview, its host, which the layer's user fills. It belongs to the windows' thread.
typedef struct WLOverlay WLOverlay;

/// What an overlay's host does. They're called on the windows' thread, with the context given with them, while other
/// threads may wait for it.
typedef struct {
    /// Fills the host, Win32's handle `host`, when the overlay is first shown. The host has its parent, and isn't
    /// visible yet. Its size is empty: it receives the overlay's afterwards, with `WM_SIZE`.
    void (*fill)(void *context, void *host);
    /// Handles a message of the host before the system, or `NULL` if the system handles them all. It returns whether
    /// `answer` is the answer to the message.
    bool (*_Nullable message)(
        void *context,
        void *host,
        uint32_t message,
        uintptr_t wParam,
        intptr_t lParam,
        intptr_t *answer
    );
    /// Releases the context, which isn't used afterwards. It's called on any thread.
    void (*release)(void *context);
} WLOverlayHandlers;

/// Creates an overlay, which has no host until it's first shown.
WLOverlay *WLOverlayCreate(const WLOverlayHandlers *handlers, void *context);

/// Destroys an overlay and its host, with the windows in it. It can't be used afterwards.
void WLOverlayDestroy(WLOverlay *overlay);

/// Answers Win32's handle of an overlay's host, or `NULL` if it was never shown.
void *_Nullable WLOverlayGetHandle(const WLOverlay *overlay);

/// Shows an overlay in front of a window's webview and of its other overlays, and waits until it's there. The overlay
/// leaves the window that showed it. A host that can't be created leaves the overlay without one, and a warning is
/// reported.
///
/// - Parameters:
///   - frame: Its rectangle, measured from the top-left corner of the content area.
///   - isHidden: Whether it isn't seen, until ``WLOverlaySetHidden``.
void WLWindowAddOverlay(WLWindow *window, WLOverlay *overlay, WLRect frame, bool isHidden);

/// Takes an overlay away from the window that shows it, if any, and waits until it isn't there. Its host goes on
/// existing, with what is in it, until the overlay is destroyed. A window that is destroyed does the same with its
/// overlays.
void WLOverlayRemove(WLOverlay *overlay);

/// Sets the rectangle of an overlay that was shown, measured from the top-left corner of the content area. The host
/// keeps it, in points, when the window moves to a screen of another scale.
void WLOverlaySetFrame(WLOverlay *overlay, WLRect frame);

/// Hides an overlay that was shown, or shows it again.
void WLOverlaySetHidden(WLOverlay *overlay, bool isHidden);

// Status items

/// An icon of the application's in the notification area of the taskbar, with a menu, a window, or both.
typedef struct WLStatusItem WLStatusItem;

/// Where an image of a status item's icon comes from.
typedef enum WL_CLOSED {
    /// There's no image.
    WLIconImageNone,
    /// An `.ico` file, from which the system takes the closest size.
    WLIconImageICOFile,
    /// The bytes of a PNG image, scaled to the size with its proportions.
    WLIconImagePNG,
} WLIconImageKind;

/// An image of a status item's icon.
typedef struct {
    /// Where it comes from.
    WLIconImageKind kind;
    /// The path of the `.ico` file, if it's one.
    const uint16_t *_Nullable path;
    /// The bytes of the PNG image, if it's one.
    const uint8_t *_Nullable png;
    /// The number of bytes of the image.
    size_t pngLength;
} WLIconImage;

/// What happened to a status item.
typedef enum WL_CLOSED {
    /// The user clicked the icon, or chose it with the keyboard, to show or hide the item's window: with the primary
    /// button, or, if the item has no menu, with the secondary.
    WLStatusItemClicked,
    /// The user chose an item of its menu.
    WLStatusItemMenuItemChosen,
    /// It no longer exists. It's always the last event: the context isn't used afterwards.
    WLStatusItemDestroyed,
} WLStatusItemEventKind;

/// An event of a status item.
typedef struct {
    /// What happened.
    WLStatusItemEventKind kind;
    /// The identifier of the item of the menu, if one was chosen.
    uint16_t item;
} WLStatusItemEvent;

/// Receives the events of a status item, with the context given with it.
typedef void (*WLStatusItemHandler)(void *context, const WLStatusItemEvent *event);

/// Creates a status item, which isn't in the notification area until it has an icon.
///
/// Without a window, a click with either button opens the menu, if the item has one. With one, the primary button is
/// an event, and the secondary opens the menu, or is an event too if there's no menu. The item is added again when the
/// taskbar is, as after Explorer restarts.
///
/// - Returns: The result. If it's a failure, there's no item, and the context isn't used.
WLResult WLStatusItemCreate(WLStatusItemHandler handler, void *context, WLStatusItem *_Nullable *_Nonnull item);

/// Removes a status item from the notification area, and waits until it no longer exists. It can't be used afterwards.
void WLStatusItemDestroy(WLStatusItem *item);

/// Gives a status item its icon: the image shown on a taskbar of either colour, and those shown on a light and a dark
/// one, each of which can have none. The item is removed from the notification area while it has no image, and its
/// image changes with the taskbar's colour and the size of the notification area's icons. An image that can't be used
/// leaves the item with the icon it had, and a warning is reported.
void WLStatusItemSetIcon(
    WLStatusItem *item,
    const WLIconImage *image,
    const WLIconImage *lightImage,
    const WLIconImage *darkImage
);

/// Sets the text shown when the pointer rests on the icon, which is also its label for accessibility, or removes it
/// for `NULL`. The system shows 127 characters at most.
void WLStatusItemSetToolTip(WLStatusItem *item, const uint16_t *_Nullable toolTip);

/// Gives a status item a menu, whose items are those given, as a menu bar's, or takes it away if there are none. The
/// shortcuts are shown, but only the mnemonics work while the menu is open. While the menu is open, the new one waits
/// for it to close.
void WLStatusItemSetMenu(WLStatusItem *item, const WLMenuItem *_Nullable items, size_t count);

/// Says whether a click on a status item's icon shows a window.
void WLStatusItemSetHasWindow(WLStatusItem *item, bool hasWindow);

/// Moves a window beside a status item's icon, between the icon and the rest of the screen, within the area that the
/// taskbar leaves; or, if the system doesn't say where the icon is, beside the pointer.
void WLStatusItemPlaceWindow(WLStatusItem *item, WLWindow *window);

/// Answers whether the pointer is over a status item's icon.
bool WLStatusItemContainsPointer(WLStatusItem *item);

// Webviews

/// A webview, which fills a window's content area.
typedef struct WLWebView WLWebView;

/// A request of a page that the layer's user answers.
typedef struct WLResourceRequest WLResourceRequest;

/// What a webview is like.
typedef struct {
    /// The directory of the pages' data. That of the process's first webview is the one used.
    const uint16_t *dataFolder;
    /// The URLs whose requests are events, with `*` for any characters.
    const uint16_t *servedURLs;
    /// Whether it draws a background under the page.
    bool drawsBackground;
} WLWebViewOptions;

/// What happened in a webview.
typedef enum WL_CLOSED {
    /// It can't be created: `result` says why.
    WLWebViewFailed,
    /// The page is about to go to `url` from `currentURL`, unless it isn't allowed.
    WLWebViewNavigationStarting,
    /// A new document took the page's place.
    WLWebViewContentLoading,
    /// A navigation ended.
    WLWebViewNavigationCompleted,
    /// The page asked to open `url` in a new window, which it never does.
    WLWebViewNewWindowRequested,
    /// The page sent a message.
    WLWebViewMessageReceived,
    /// The page asked for `url`, and waits for the answer to `request`.
    WLWebViewResourceRequested,
    /// One of the browser's processes ended.
    WLWebViewProcessFailed,
    /// The page's address changed, to `url`, or to none: it went to another page, or changed its own address.
    WLWebViewSourceChanged,
} WLWebViewEventKind;

/// An event of a webview. Only the fields of its kind are meaningful.
typedef struct {
    /// What happened.
    WLWebViewEventKind kind;
    /// The number of the page, as given to ``WLWebViewLoad``.
    uint64_t page;
    /// The identifier of the navigation.
    uint64_t navigation;
    /// The URL that the event is about. A message's is the sender's.
    const uint16_t *_Nullable url;
    /// The URL of the page that a navigation leaves.
    const uint16_t *_Nullable currentURL;
    /// The message, if it's text.
    const uint16_t *_Nullable text;
    /// The message in JSON, if it isn't text.
    const uint16_t *_Nullable json;
    /// The method of a request, such as `GET`.
    const uint16_t *_Nullable method;
    /// The `Range` header of a request, if it has one.
    const uint16_t *_Nullable range;
    /// The request, which must be answered with ``WLResourceRequestRespond`` or ``WLResourceRequestAbandon``.
    WLResourceRequest *_Nullable request;
    /// Why the webview can't be created.
    WLResult result;
    /// The browser's number for why a navigation failed, or which process ended.
    int32_t code;
    /// Whether the navigation is allowed.
    bool isAllowed;
    /// Whether the document is the browser's own page about an error.
    bool isErrorPage;
    /// Whether the navigation succeeded.
    bool isSuccess;
    /// Whether the navigation failed because it was cancelled.
    bool isCancelled;
    /// Whether the process that ended was the page's.
    bool isPageLost;
} WLWebViewEvent;

/// What a webview calls, with the context given with it.
typedef struct {
    /// Receives an event.
    void (*receive)(void *context, const WLWebViewEvent *event);
    /// Answers whether the page may go to a URL. The browser waits for the answer.
    bool (*allowsNavigation)(void *context, const uint16_t *url);
    /// The webview no longer exists: the context isn't used afterwards.
    void (*release)(void *context);
} WLWebViewHandlers;

/// Creates the webview of a window, which has one at most. It ends with the window.
///
/// The browser creates it later. Meanwhile, what it's asked waits.
WLWebView *_Nullable WLWebViewCreate(
    WLWindow *window,
    const WLWebViewOptions *options,
    const WLWebViewHandlers *handlers,
    void *context
);

/// Loads a page, and gives it a number, which the events carry from then on.
///
/// - Parameter script: The script that runs in every frame of the page before any of its own, or `NULL` for none.
void WLWebViewLoad(WLWebView *view, const uint16_t *url, const uint16_t *_Nullable script, uint64_t page);

/// Sends the page a message, in JSON.
void WLWebViewPostMessage(WLWebView *view, const uint16_t *json);

/// Receives the result of a script, in JSON, or `NULL` if it failed.
typedef void (*WLScriptCompletion)(void *context, const uint16_t *_Nullable json);

/// Runs a script in the page. The completion is always called, once.
void WLWebViewExecuteScript(WLWebView *view, const uint16_t *script, WLScriptCompletion completion, void *context);

/// A command that edits the page.
typedef enum WL_CLOSED {
    WLEditUndo,
    WLEditRedo,
    WLEditCut,
    WLEditCopy,
    WLEditPaste,
    WLEditDelete,
    WLEditSelectAll,
} WLEditCommand;

/// Has the page do an edit command as if the user pressed its key, such as Ctrl+C to copy: the page receives the key,
/// and the webview does the command, unless the page prevents it.
void WLWebViewPerformEdit(WLWebView *view, WLEditCommand command);

/// Answers a request of a page. The request can't be used afterwards.
///
/// - Parameter headers: The headers, one in each line, the lines separated by a carriage return and a line feed.
void WLResourceRequestRespond(
    WLResourceRequest *request,
    int32_t status,
    const uint16_t *reason,
    const uint16_t *headers,
    const uint8_t *_Nullable body,
    size_t count
);

/// Leaves a request to the browser. The request can't be used afterwards.
void WLResourceRequestAbandon(WLResourceRequest *request);

// Dialogs

/// A dialog in which the user chooses files or directories.
typedef struct WLFileDialog WLFileDialog;

/// A type of file that a dialog lists.
typedef struct {
    /// What it's called.
    const uint16_t *name;
    /// The patterns of its files' names, separated by semicolons, such as `*.png;*.jpg`.
    const uint16_t *pattern;
} WLFileType;

/// What a file dialog is like.
typedef struct {
    /// Whether the user chooses where to save a file.
    bool isSaving;
    /// Whether the user chooses directories.
    bool choosesDirectories;
    /// Whether the user can choose several.
    bool allowsMultipleSelection;
    /// Whether hidden files are shown.
    bool showsHidden;
    /// Whether choosing a shortcut chooses what it's to.
    bool followsLinks;
    /// Whether what the user chooses goes to the recent documents.
    bool addsToRecent;
    /// Whether a file that is saved must have one of the extensions listed.
    bool isStrictAboutFileTypes;
    /// The title, or `NULL` for the system's.
    const uint16_t *_Nullable title;
    /// The text of the button that accepts, or `NULL` for the system's.
    const uint16_t *_Nullable buttonLabel;
    /// The path of the directory where it starts, or `NULL` for the system's choice.
    const uint16_t *_Nullable folder;
    /// The name of the file to save, or `NULL` for none.
    const uint16_t *_Nullable fileName;
    /// The text beside the file's name, or `NULL` for the system's.
    const uint16_t *_Nullable fileNameLabel;
    /// The extension of the names without one, or `NULL` for none.
    const uint16_t *_Nullable defaultExtension;
    /// The 16 bytes of the identifier with which the system remembers the dialog, or `NULL` for none.
    const uint8_t *_Nullable identifier;
    /// The types of file that it lists.
    const WLFileType *_Nullable fileTypes;
    /// The number of types.
    size_t fileTypeCount;
} WLFileDialogOptions;

/// Creates a file dialog, without showing it. It must be released with ``WLFileDialogRelease``.
WLResult WLFileDialogCreate(const WLFileDialogOptions *options, WLFileDialog *_Nullable *_Nonnull dialog);

/// Receives the paths that the user chose; none if the dialog was dismissed, or failed, as `result` says.
typedef void (*WLFileDialogCompletion)(
    void *context,
    WLResult result,
    const uint16_t *_Nonnull const *_Nonnull paths,
    size_t count
);

/// Shows a file dialog over a window, or on its own. The completion is always called, once.
void WLFileDialogShow(
    WLFileDialog *dialog,
    WLWindow *_Nullable owner,
    WLFileDialogCompletion completion,
    void *context
);

/// Dismisses a file dialog, as if the user had.
void WLFileDialogCancel(WLFileDialog *dialog);

/// Releases a file dialog, which ends when it's no longer shown.
void WLFileDialogRelease(WLFileDialog *dialog);

// Printing

/// The orientation of the paper.
typedef enum WL_CLOSED {
    /// The printer's own.
    WLPrintOrientationDefault,
    WLPrintOrientationPortrait,
    WLPrintOrientationLandscape,
} WLPrintOrientation;

/// Whether both sides of the paper are printed.
typedef enum WL_CLOSED {
    /// The printer's own.
    WLPrintDuplexDefault,
    WLPrintDuplexOneSided,
    /// Both sides, turned on the long edge.
    WLPrintDuplexLongEdge,
    /// Both sides, turned on the short edge.
    WLPrintDuplexShortEdge,
} WLPrintDuplex;

/// Whether the printer prints colours.
typedef enum WL_CLOSED {
    /// The printer's own.
    WLPrintColorDefault,
    WLPrintColorColor,
    WLPrintColorGrayscale,
} WLPrintColor;

/// How a page is printed: what the user chose in a print dialog, and what the application asks.
typedef struct {
    /// The printer's name, or `NULL` for the default printer.
    const uint16_t *_Nullable printerName;
    /// The pages, such as `1-3,5`, or `NULL` for all of them.
    const uint16_t *_Nullable pageRanges;
    /// The number of copies, from 1.
    int32_t copies;
    /// Whether the copies are collated, each one whole before the next.
    bool collates;
    WLPrintOrientation orientation;
    WLPrintDuplex duplex;
    WLPrintColor color;
    /// The size of the paper, in inches, in portrait; zero for the printer's own.
    double paperWidth;
    double paperHeight;
    /// How much the content is scaled, from 0.1 to 2.
    double scaleFactor;
    /// Whether the backgrounds of the page are printed.
    bool printsBackgrounds;
    /// Whether the browser prints a header and a footer, with the title, the URL, the date and the page's number.
    bool printsHeaderAndFooter;
} WLPrintSettings;

/// The system's print dialog, `PrintDlgEx`, in which the user chooses the printer and how to print.
typedef struct WLPrintDialog WLPrintDialog;

/// Creates a print dialog that starts with the default printer, in the given orientation, without showing it. It must
/// be released with ``WLPrintDialogRelease``.
WLPrintDialog *WLPrintDialogCreate(WLPrintOrientation orientation);

/// Receives what the user chose; `NULL` if the dialog was dismissed, or failed, as `result` says.
typedef void (*WLPrintDialogCompletion)(void *context, WLResult result, const WLPrintSettings *_Nullable settings);

/// Shows a print dialog over a window, which it needs. The completion is always called, once. The settings that it
/// receives scale by 1, and print neither backgrounds nor a header and a footer.
void WLPrintDialogShow(WLPrintDialog *dialog, WLWindow *owner, WLPrintDialogCompletion completion, void *context);

/// Dismisses a print dialog, as if the user had.
void WLPrintDialogCancel(WLPrintDialog *dialog);

/// Releases a print dialog, which ends when it's no longer shown.
void WLPrintDialogRelease(WLPrintDialog *dialog);

/// How printing a page ended.
typedef enum WL_CLOSED {
    WLPrintSucceeded,
    /// The printer wasn't found, or is offline or in an error.
    WLPrintPrinterUnavailable,
    WLPrintFailed,
} WLPrintStatus;

/// Receives how printing ended, and the browser's result.
typedef void (*WLPrintCompletion)(void *context, WLResult result, WLPrintStatus status);

/// Prints the webview's page, without a dialog. The completion is always called, once.
void WLWebViewPrint(WLWebView *view, const WLPrintSettings *settings, WLPrintCompletion completion, void *context);

/// Prints the webview's page to a PDF file, without a dialog. The completion is always called, once, with
/// ``WLPrintSucceeded`` or ``WLPrintFailed``.
void WLWebViewPrintToPDF(
    WLWebView *view,
    const uint16_t *path,
    const WLPrintSettings *settings,
    WLPrintCompletion completion,
    void *context
);

// Modal dialogs

/// A dialog of the layer's own that asks the user something over a window, with text fields and buttons, modal only
/// for that window.
///
/// It's a dialog of the system's class, without a template, which the windows' thread handles with the others' messages,
/// so it holds no thread. Its owner is disabled while it's shown. Its title is in bold, with the message under it and the
/// fields under the message, each under its title, and the buttons are in a row at the trailing end, in their order,
/// the primary one, the last, at the end, as on the other platforms. Its caption is the owner's title, or its own if the owner has none.
///
/// The identifiers of its controls, with which `GetDlgItem` finds them, are ``WLModalDialogButtonID`` plus the index
/// of a button, ``WLModalDialogFieldID`` plus the index of a field, and ``WLModalDialogFieldTitleID`` plus that of a
/// field's title.
typedef struct WLModalDialog WLModalDialog;

/// The identifier of a modal dialog's first button.
#define WLModalDialogButtonID 100
/// The identifier of a modal dialog's first field.
#define WLModalDialogFieldID 200
/// The identifier of the title of a modal dialog's first field.
#define WLModalDialogFieldTitleID 300

/// A text field of a modal dialog.
typedef struct {
    /// The title over it; empty for none.
    const uint16_t *title;
    /// The text it starts with.
    const uint16_t *initialValue;
    /// Whether it shows a dot for each character, as for a password.
    bool hidesCharacters;
} WLModalDialogField;

/// What a modal dialog is like.
typedef struct {
    /// The title, in bold.
    const uint16_t *title;
    /// The text under the title; may be empty.
    const uint16_t *message;
    /// The fields, in their order.
    const WLModalDialogField *_Nullable fields;
    size_t fieldCount;
    /// The buttons' titles: the last is the primary one, which the Return key chooses. One at least.
    const uint16_t *_Nonnull const *_Nonnull buttons;
    size_t buttonCount;
    /// The index of the button that the Escape key and the close button choose, or -1 for none, in which case the close
    /// button is disabled.
    int32_t cancelIndex;
} WLModalDialogOptions;

/// Creates a modal dialog, without showing it. It must be released with ``WLModalDialogRelease``.
WLModalDialog *WLModalDialogCreate(const WLModalDialogOptions *options);

/// Receives how a modal dialog ended: the index of the chosen button, or -1 if it was dismissed, and the texts of the
/// fields, in their order.
typedef void (*WLModalDialogCompletion)(
    void *context,
    int32_t button,
    const uint16_t *_Nonnull const *_Nonnull texts,
    size_t count
);

/// Shows a modal dialog over a window, after restoring it if it's minimised, and returns at once. The completion is
/// always called, once, on the windows' thread.
void WLModalDialogShow(WLModalDialog *dialog, WLWindow *owner, WLModalDialogCompletion completion, void *context);

/// Receives the texts of a modal dialog's fields.
typedef void (*WLModalDialogTextsReceiver)(void *context, const uint16_t *_Nonnull const *_Nonnull texts, size_t count);

/// Dismisses a modal dialog, without choosing a button, and waits for it. `receive` is called before this function
/// returns, with the texts that the fields had, or their initial values if the dialog wasn't shown, unless the windows'
/// thread has ended. The completion of ``WLModalDialogShow`` is called too, with no button.
void WLModalDialogDismiss(WLModalDialog *dialog, WLModalDialogTextsReceiver receive, void *context);

/// The dialog's window, an `HWND`, while it's shown, or `NULL`.
void *_Nullable WLModalDialogWindow(WLModalDialog *dialog);

/// Releases a modal dialog, which is dismissed if it's still shown.
void WLModalDialogRelease(WLModalDialog *dialog);

/// Receives whether the user answered yes.
typedef void (*WLMessageCompletion)(void *context, bool isAccepted);

/// Shows a message about an error, with a button to dismiss it, or, if it's a question, with one for each answer. The
/// completion is always called, once.
void WLShowError(
    const uint16_t *message,
    const uint16_t *title,
    bool isQuestion,
    WLMessageCompletion completion,
    void *context
);

/// Opens a URL in the system's browser or mail client.
void WLOpenURL(const uint16_t *url);

// The application's instances

/// Receives a message of a later instance of the application, on the windows' thread. The later instance waits until it
/// returns.
typedef void (*WLInstanceMessageHandler)(const uint16_t *message);

/// Makes this process the first instance of the application named `name`, unless another process of the user's session
/// already is, and then passes the messages that later instances send it to `handler`.
///
/// The instances find each other by a mutex of the session's, `Local\<name>.SwiftDuet`, which the first one holds until
/// it exits, and by a window of the windows' thread that only receives messages, whose title is `name`. Each process
/// claims once at most.
///
/// - Parameters:
///   - name: The application's name, such as its identifier in reverse DNS.
///   - handler: What receives the messages of later instances, if this one is the first.
///   - isFirst: Where to write whether this process is the first instance.
/// - Returns: The result; when it failed, this process isn't the first instance, and no other knows about it.
WLResult WLClaimInstance(const uint16_t *name, WLInstanceMessageHandler handler, bool *isFirst);

/// Sends a message to the first instance of the application named `name`, which ``WLClaimInstance`` made another
/// process, lets that process take the foreground, and waits until it has received the message. It can be called on
/// any thread.
///
/// - Parameters:
///   - name: The application's name, as the first instance claimed it.
///   - message: The message.
///   - timeout: How long to wait, in milliseconds, for the first instance's window, which it may not have yet as it
///     starts, and then for its answer.
/// - Returns: The result; `HRESULT_FROM_WIN32(ERROR_TIMEOUT)` if the first instance's window didn't appear in time.
WLResult WLSendToFirstInstance(const uint16_t *name, const uint16_t *message, uint32_t timeout);

// Files

/// Writes in `buffer` the final path of a file or directory that exists, as the system has it after following its
/// symbolic links, junctions and mapped drives, such as `\\?\C:\Users` or `\\?\UNC\server\share`. It can be called
/// on any thread.
///
/// - Returns: The number of characters written, without the zero at the end; the capacity that the path needs, with the
///   zero, if `buffer` is too small; or zero if the file can't be opened.
size_t WLFinalPath(const uint16_t *path, uint16_t *buffer, size_t capacity);

// The clipboard

/// A kind of the clipboard's content that the layer reads and writes.
typedef enum WL_CLOSED {
    /// Text: `CF_UNICODETEXT`. Its bytes are a text, with its zero.
    WLClipboardText,
    /// An image, whose bytes are a PNG image: the format registered as `PNG`, or a bitmap, `CF_DIBV5` or `CF_DIB`,
    /// converted.
    WLClipboardImage,
    /// Files: `CF_HDROP`. Its bytes are the files' paths, each followed by a zero, with a zero after the last.
    WLClipboardFiles,
} WLClipboardKind;

/// Receives what was read from the clipboard: its kind and its bytes, which last until it returns.
typedef void (*WLClipboardHandler)(void *context, WLClipboardKind kind, const void *bytes, size_t length);

/// Reads the clipboard's files, if it has any, or else its content of a kind, if it has it, and passes it to `handler`
/// on the calling thread. It waits for the windows' thread, which tries again for a moment while another application
/// holds the clipboard.
///
/// A bitmap of 32 bits whose alpha channel is all zero, as many applications write them, is taken as opaque.
///
/// - Returns: The result; `S_FALSE` if the clipboard has neither, and then `handler` isn't called.
WLResult WLClipboardRead(WLClipboardKind kind, WLClipboardHandler handler, void *context);

/// Replaces the clipboard's content with content of a kind, whose bytes are as ``WLClipboardKind`` says.
///
/// An image is put in the clipboard as it is, in the format registered as `PNG`, and as a bitmap, `CF_DIBV5`, of 32
/// bits with an alpha channel, which isn't premultiplied. Files are put in it with `Preferred DropEffect` as a copy, so
/// that Explorer copies them. If the content can't be made, such as an image that can't be decoded, or the clipboard
/// can't be written, it's left as it was, with a warning.
void WLClipboardWrite(WLClipboardKind kind, const void *bytes, size_t length);

/// Empties the clipboard. If it can't, a warning is reported.
void WLClipboardClear(void);

// The registry

/// The types of the registry's values that the layer reads and writes, numbered as the registry numbers them.
typedef enum WL_CLOSED {
    /// `REG_SZ`: a text.
    WLRegistryString = 1,
    /// `REG_EXPAND_SZ`: a text with environment variables, such as `%USERPROFILE%`.
    WLRegistryExpandableString = 2,
    /// `REG_BINARY`: bytes.
    WLRegistryBinary = 3,
    /// `REG_DWORD`: a 32-bit number, little-endian.
    WLRegistryDword = 4,
    /// `REG_MULTI_SZ`: texts, each followed by a zero, and a zero after the last.
    WLRegistryMultiString = 7,
    /// `REG_QWORD`: a 64-bit number, little-endian.
    WLRegistryQword = 11,
} WLRegistryType;

/// Receives a value of a key: its name, its type and its bytes, which last until it returns.
typedef void (*WLRegistryValueHandler)(
    void *context,
    const uint16_t *name,
    WLRegistryType type,
    const void *bytes,
    size_t length
);

/// Calls `handler` with each value of a key of `HKEY_CURRENT_USER` whose type is one of ``WLRegistryType``'s, on the
/// calling thread. It can be called on any thread.
///
/// - Returns: The result; `HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)` if the key doesn't exist.
WLResult WLReadRegistryValues(const uint16_t *path, WLRegistryValueHandler handler, void *context);

/// Sets a value of a key of `HKEY_CURRENT_USER`, and creates the key, and those above it, if they don't exist. It can
/// be called on any thread.
WLResult WLWriteRegistryValue(
    const uint16_t *path,
    const uint16_t *name,
    WLRegistryType type,
    const void *_Nullable bytes,
    size_t length
);

/// Deletes a value of a key of `HKEY_CURRENT_USER`. A value or a key that doesn't exist is no failure. It can be called
/// on any thread.
WLResult WLDeleteRegistryValue(const uint16_t *path, const uint16_t *name);

// Credentials

/// The largest secret of a credential, in bytes: `CRED_MAX_CREDENTIAL_BLOB_SIZE`.
#define WL_CREDENTIAL_MAX_SIZE 2560

/// Reads the secret of the user's generic credential named `target`, `CRED_TYPE_GENERIC`, into `bytes`, which has room
/// for ``WL_CREDENTIAL_MAX_SIZE`` bytes, and its length into `length`, on the calling thread. It can be called on any
/// thread.
///
/// - Returns: The result; `HRESULT_FROM_WIN32(ERROR_NOT_FOUND)` if there's no such credential.
WLResult WLReadCredential(const uint16_t *target, void *bytes, size_t *length);

/// Writes the user's generic credential named `target`, in place of the one that was there, kept on this computer for
/// every logon session of the user, `CRED_PERSIST_LOCAL_MACHINE`. It can be called on any thread.
///
/// - Returns: The result; `E_INVALIDARG` if the secret has more than ``WL_CREDENTIAL_MAX_SIZE`` bytes.
WLResult WLWriteCredential(const uint16_t *target, const void *_Nullable bytes, size_t length);

/// Deletes the user's generic credential named `target`. A credential that doesn't exist is no failure. It can be
/// called on any thread.
WLResult WLDeleteCredential(const uint16_t *target);

/// Receives the name of a credential, which lasts until it returns.
typedef void (*WLCredentialNameHandler)(void *context, const uint16_t *name);

/// Calls `handler` with the name of each of the user's generic credentials whose name matches `filter`, a prefix
/// followed by `*`, on the calling thread. It can be called on any thread.
///
/// - Returns: The result. No credential that matches is no failure.
WLResult WLListCredentials(const uint16_t *filter, WLCredentialNameHandler handler, void *context);

#pragma clang assume_nonnull end

#endif
