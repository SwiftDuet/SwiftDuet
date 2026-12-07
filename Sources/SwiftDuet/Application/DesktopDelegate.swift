import Foundation

/// The methods that respond to application-wide events.
///
/// Set an object that adopts this protocol as ``Desktop/delegate`` to handle the application's launch, termination and
/// reopening, and to give the application's menu bar. Each window's own events go to the ``Window`` instead.
///
/// Every method has a default implementation, which does nothing or, for the `should…` methods, returns `true`.
/// Implement only the methods you need.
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
    /// Tells the delegate that the application has finished launching.
    ///
    /// This is the usual place to attach the first windows.
    func didFinishLaunching()

    /// Asks the delegate whether the application should terminate.
    ///
    /// SwiftDuet calls this method when termination is requested: by ⌘Q, by the Quit menu item, from the Dock, by
    /// ``Desktop/terminate()``, when the last window closes, or, on Linux, when the process gets `SIGTERM`, as when the
    /// session ends. Each attached window's
    /// ``Window/shouldClose()`` is asked first; this method is called only if all of them return `true`. The
    /// method is asynchronous so the answer can wait, for example, for the user to confirm.
    ///
    /// - Returns: `true` to let the application terminate; `false` to cancel termination. The default implementation
    /// returns `true`.
    func shouldTerminate() async -> Bool

    /// Tells the delegate that the application is about to terminate.
    ///
    /// Termination can no longer be cancelled. This is the last chance to save data.
    func willTerminate()

    /// Asks the delegate whether the application should reopen, after the user clicks its icon in the Dock.
    ///
    /// Use this method to attach a window again when none is visible.
    ///
    /// - Parameter hasVisibleWindows: Whether the application has any visible windows.
    /// - Returns: `true` to let the system do its usual reopening, such as restoring minimised windows; `false` if you
    /// handled it. The default implementation returns `true`.
    func shouldReopen(hasVisibleWindows: Bool) -> Bool

    /// Tells the delegate to open files or URLs.
    ///
    /// The system calls this method when the user opens a file or URL associated with the application, for example by
    /// double-clicking a document. On macOS, the associations are declared in the application's
    /// `Info.plist`. On Linux, they're the arguments of the command line, as a desktop's launcher passes them from the
    /// application's `.desktop` file: each argument that starts with a scheme and `://` is a URL, and each other,
    /// except an option that starts with `-`, is the path of a file. They come before ``didFinishLaunching()``, as they
    /// do on macOS when the application is launched to open them.
    ///
    /// - Parameter urls: The files or URLs to open.
    func open(urls: [URL])

    /// The application's menu bar, or `nil` to have none.
    ///
    /// SwiftDuet reads it when the application starts to run, when the delegate is replaced, and each time
    /// ``Desktop/updateMenuBar()`` is called, so call that method after the state that the menus show changes:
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
    /// On macOS, it's the menu bar at the top of the screen whenever the main window has none of its own, so it should
    /// have the application menu, and the Edit menu, without which the page has no shortcuts to copy and paste. On
    /// Windows, where each window has its own menu bar, it's shown by the first window attached when no other window
    /// was, unless that window has a menu bar of its own (``Window/menuBar``), and its shortcuts work only there. So it
    /// is on Linux.
    ///
    /// The default implementation returns ``MenuBar/standard`` on macOS, and `nil` on Windows and Linux.
    var menuBar: MenuBar? { get }
}

public extension DesktopDelegate {
    /// Does nothing.
    func didFinishLaunching() {
    }

    /// Returns `true`, which lets the application terminate.
    func shouldTerminate() async -> Bool {
        true
    }

    /// Does nothing.
    func willTerminate() {
    }

    /// Returns `true`, which lets the system do its usual reopening.
    func shouldReopen(hasVisibleWindows: Bool) -> Bool {
        true
    }

    /// Does nothing.
    func open(urls: [URL]) {
    }

    /// Returns the platform's default: ``MenuBar/standard`` on macOS, and `nil` on Windows.
    var menuBar: MenuBar? {
        MenuBar.platformDefault
    }
}
