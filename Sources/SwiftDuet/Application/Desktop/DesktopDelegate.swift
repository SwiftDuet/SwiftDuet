import Foundation

/// Delegate callbacks handling application-wide lifecycle events.
///
/// Assign an instance to ``Desktop/delegate`` to respond to launch, termination, reopen events, URL/file openings,
/// changes of the system's appearance, clicks on notifications and global hotkeys that don't work, and to provide the
/// application menu bar. Per-window events are handled by ``Window`` subclasses instead.
///
/// Every method has a default no-op implementation (or returns `true` for `should…` methods), so implement only the
/// hooks you need.
///
/// ```swift
/// final class AppDelegate: DesktopDelegate {
///     let window = MainWindow(index: indexURL)
///
///     func didFinishLaunching() {
///         Desktop.shared.attach(window)
///     }
/// }
///
/// Desktop.shared.delegate = AppDelegate()
/// Desktop.shared.run()
/// ```
@MainActor
public protocol DesktopDelegate: AnyObject {
    /// Called once the application has finished launching (the usual place to attach initial windows).
    func didFinishLaunching()

    /// Queries whether the application should terminate.
    ///
    /// Called on termination requests from `⌘Q`, Quit menu items, the Dock, ``Desktop/terminate()``, last-window
    /// closure, or `SIGTERM` on Linux. Runs asynchronously after all attached windows have returned `true` from
    /// ``Window/shouldClose()``, allowing time for user confirmation dialogs.
    ///
    /// - Returns: `true` to allow termination, or `false` to cancel it. Defaults to `true`.
    func shouldTerminate() async -> Bool

    /// Called immediately before the process terminates, when termination can no longer be cancelled (the final
    /// opportunity to save state).
    func willTerminate()

    /// Queries whether the application should reopen when the user activates its Dock icon (or launches a second
    /// instance without arguments when ``isSingleInstance`` is `true` on Windows or Linux).
    ///
    /// Default system behaviour restores minimised windows on macOS or activates the first visible non-status-item
    /// window on Windows and Linux. Return `false` if you attach or show windows yourself.
    ///
    /// - Parameter hasVisibleWindows: Whether any window is currently visible.
    /// - Returns: `true` to perform default system reopen behaviour, or `false` if handled manually. Defaults to
    /// `true`.
    func shouldReopen(hasVisibleWindows: Bool) -> Bool

    /// Opens files or custom-scheme URLs passed to the application.
    ///
    /// Invoked when a user opens an associated document or when an external application (such as a web browser during
    /// OAuth login) opens a URL registered under ``Desktop/urlSchemes``.
    ///
    /// - **macOS**: Associations come from `Info.plist`. Files/URLs arrive in the running instance and activate the
    /// app.
    /// - **Windows & Linux**: Associations arrive via command-line arguments (`<scheme>://` arguments as URLs; other
    /// non-option arguments as file paths), delivered before ``didFinishLaunching()``. When ``isSingleInstance`` is
    /// enabled, secondary launches forward their URLs here and exit; unlike macOS, the receiving instance is not
    /// activated automatically, so call ``Window/activate()`` explicitly:
    ///
    /// ```swift
    /// func open(urls: [URL]) {
    ///     for url in urls where url.scheme == "myapp" {
    ///         loginWindow.finishLogin(with: url)
    ///         loginWindow.activate()
    ///     }
    /// }
    /// ```
    ///
    /// Secondary launches grant foreground activation permission on Windows and supply an XDG activation token for the
    /// next ``Window/activate()`` call on Linux Wayland.
    ///
    /// - Parameter urls: Files or URLs to open.
    func open(urls: [URL])

    /// Whether secondary launches forward arguments to an already-running instance on Windows and Linux instead of
    /// starting a separate process.
    ///
    /// When `true`, a second instance passes its command-line files/URLs to ``open(urls:)`` (or triggers
    /// ``shouldReopen(hasVisibleWindows:)`` if launched without arguments) and exits inside
    /// ``Desktop/run(prewarmsWebView:)`` before ``didFinishLaunching()``. Attach initial windows in
    /// ``didFinishLaunching()`` rather than before ``Desktop/run(prewarmsWebView:)``. Strongly recommended when
    /// handling ``Desktop/urlSchemes`` callbacks on Windows and Linux.
    ///
    /// Requires a valid ``Desktop/applicationID`` (otherwise falls back to `false` after logging a programming error).
    /// Matches instances for the same user session via a message-only window on Windows and a session D-Bus name on
    /// Linux (if no session D-Bus exists on Linux, every launch runs independently).
    ///
    /// Evaluated once inside ``Desktop/run(prewarmsWebView:)``. Ignored on macOS, where bundles are single-instance by
    /// default. Defaults to `false`.
    var isSingleInstance: Bool { get }

    /// Application-wide menu bar, or `nil` for none.
    ///
    /// Read at launch, when setting the delegate, and whenever ``Desktop/updateMenuBar()`` is called:
    ///
    /// ```swift
    /// var menuBar: MenuBar? {
    ///     MenuBar {
    ///         Menu.application
    ///         Menu("&File") {
    ///             MenuItem("&New Window", shortcut: "n") { Desktop.shared.attach(DocumentWindow()) }
    ///             MenuItem.close
    ///             #if os(Windows)
    ///             MenuItem.separator
    ///             MenuItem.quit
    ///             #endif
    ///         }
    ///         Menu.edit
    ///         Menu.window
    ///     }
    /// }
    /// ```
    ///
    /// On macOS, this serves as the top screen menu bar whenever the main window has no menu bar of its own (include
    /// `Menu.application` and `Menu.edit` so copy/paste shortcuts work). On Windows and Linux, it renders inside the
    /// first attached window unless that window defines its own ``Window/menuBar``.
    ///
    /// Defaults to ``MenuBar/standard`` on macOS and `nil` on Windows and Linux.
    var menuBar: MenuBar? { get }

    /// Tells the delegate that the system's appearance changed, from light to dark or back.
    ///
    /// Called on the main actor when the user changes it while the application runs, before each attached window's
    /// ``Window/didChangeAppearance(to:)``. ``Desktop/appearance`` is already the new one. Pages don't need it: CSS's
    /// `prefers-color-scheme` follows the system on its own.
    ///
    /// ```swift
    /// func didChangeAppearance(to appearance: Appearance) {
    ///     statusItem.update()
    /// }
    /// ```
    ///
    /// - Parameter appearance: The new appearance.
    func didChangeAppearance(to appearance: Appearance)

    /// Tells the delegate that the user clicked one of the application's notifications, or a button of one.
    ///
    /// ```swift
    /// func didRespond(to response: UserNotificationResponse) {
    ///     guard let path = response.userInfo["path"] else {
    ///         return
    ///     }
    ///     switch response.action {
    ///     case .button("reveal"):
    ///         window.reveal(path)
    ///     default:
    ///         window.open(path)
    ///     }
    ///     window.activate()
    /// }
    /// ```
    ///
    /// Always called after ``didFinishLaunching()``, including when the click started the application, which macOS and
    /// Windows do for a notification of an earlier run. SwiftDuet brings no window to the front: call
    /// ``Window/activate()`` if the response needs one.
    ///
    /// - Parameter response: The notification, by its identifier and its own data, and what the user clicked.
    func didRespond(to response: UserNotificationResponse)

    /// Tells the delegate that one of ``Desktop/globalHotkeys`` doesn't work, because the system didn't register it.
    ///
    /// ```swift
    /// func didFailToRegister(_ hotkey: Hotkey, error: HotkeyError) {
    ///     if error == .taken {
    ///         settingsWindow.warn("Another application uses the shortcut for “\(hotkey.description)”.")
    ///     }
    /// }
    /// ```
    ///
    /// Called once for each hotkey that fails, after the hotkeys are set and always after ``didFinishLaunching()``. The
    /// others work. On Linux, the answer comes only after the user's, if the desktop asks. SwiftDuet also logs the
    /// failure to ``SDLogger/swiftDuet``.
    ///
    /// - Parameters:
    ///   - hotkey: The hotkey that doesn't work.
    ///   - error: Why it doesn't.
    func didFailToRegister(_ hotkey: Hotkey, error: HotkeyError)
}

public extension DesktopDelegate {
    /// Default no-op implementation.
    func didFinishLaunching() {
    }

    /// Default implementation returning `true` to allow termination.
    func shouldTerminate() async -> Bool {
        true
    }

    /// Default no-op implementation.
    func willTerminate() {
    }

    /// Default implementation returning `true` for standard system reopen behaviour.
    func shouldReopen(hasVisibleWindows: Bool) -> Bool {
        true
    }

    /// Default no-op implementation.
    func open(urls: [URL]) {
    }

    /// Default implementation returning `false` (allow independent processes on Windows and Linux).
    var isSingleInstance: Bool {
        false
    }

    /// Platform default menu bar (``MenuBar/standard`` on macOS; `nil` on Windows and Linux).
    var menuBar: MenuBar? {
        MenuBar.platformDefault
    }

    /// Default no-op implementation.
    func didChangeAppearance(to appearance: Appearance) {
    }

    /// Default no-op implementation.
    func didRespond(to response: UserNotificationResponse) {
    }

    /// Default no-op implementation.
    func didFailToRegister(_ hotkey: Hotkey, error: HotkeyError) {
    }
}
