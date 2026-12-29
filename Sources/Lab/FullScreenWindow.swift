import Foundation
import SwiftDuet

/// Demonstration window for ``Window/enterFullScreen()`` and ``Window/exitFullScreen()``.
///
/// The log says when the window enters and leaves full screen, along with its other changes of state, and its size. A
/// second window does the same without a frame.
@Exposed("Web/FullScreenWindow.js")
final class FullScreenWindow: LogWindow {
    /// Whether this is the second window, without a frame, which opens no other.
    @Tell var isSecond: Bool
    /// The state of the window, shown on the page.
    @Tell var state = ""
    /// The window without a frame, created when it's first asked for.
    private lazy var second = FullScreenWindow(beside: self, isSecond: true)

    /// HTML page with the buttons and the event log.
    override var page: any Page {
        LocalPage(lab: "fullscreen")
    }

    /// F11, the usual shortcut on Windows and Linux, on every platform.
    override var hotkeys: [Hotkey] {
        [
            Hotkey("fullScreen", description: "Full screen", shortcut: KeyboardShortcut(.function(11), modifiers: [])) {
                self.toggleFullScreen()
            },
        ]
    }

    /// Creates the window positioned beside `window`.
    ///
    /// - Parameters:
    ///   - window: The window to be beside.
    ///   - isSecond: Whether it's the second one, without a frame.
    init(beside window: Window, isSecond: Bool = false) {
        self.isSecond = isSecond
        super.init(
            title: "SwiftDuet Lab: Full screen",
            size: Size(width: 460, height: 480),
            position: .beside(window, .rightTop, spacing: 16),
            configuration: .normal.frameless(isSecond)
        )
        updateState()
    }

    /// Enters full screen, or leaves it.
    @Invocable func toggleFullScreen() {
        if isFullScreen {
            log("exitFullScreen()")
            exitFullScreen()
        }
        else {
            log("enterFullScreen()")
            enterFullScreen()
        }
    }

    /// Enters full screen and leaves it at once.
    @Invocable func enterAndExit() {
        log("enterFullScreen(), exitFullScreen()")
        enterFullScreen()
        exitFullScreen()
    }

    /// Maximises the window.
    @Invocable func maximizeWindow() {
        log("maximize()")
        maximize()
    }

    /// Minimises the window.
    @Invocable func minimizeWindow() {
        log("minimize()")
        minimize()
    }

    /// Restores the window.
    @Invocable func restoreWindow() {
        log("restore()")
        restore()
    }

    /// Closes the window.
    @Invocable func closeWindow() {
        close()
    }

    /// Opens the window without a frame.
    @Invocable func openSecondWindow() {
        second.open()
    }

    /// Logs that the window entered full screen.
    override func didEnterFullScreen() {
        log("didEnterFullScreen()")
        updateState()
    }

    /// Logs that the window left full screen.
    override func didExitFullScreen() {
        log("didExitFullScreen()")
        updateState()
    }

    /// Logs that the window was maximised.
    override func didMaximize() {
        log("didMaximize()")
        updateState()
    }

    /// Logs that the window was minimised.
    override func didMinimize() {
        log("didMinimize()")
        updateState()
    }

    /// Logs that the window was restored.
    override func didRestore() {
        log("didRestore()")
        updateState()
    }

    /// Shows the new size.
    override func didResize(to size: Size) {
        updateState()
    }

    /// Updates the state shown on the page.
    private func updateState() {
        state = "\(Int(size.width.rounded())) × \(Int(size.height.rounded())), isFullScreen: \(isFullScreen), "
            + "isMaximized: \(isMaximized), isMinimized: \(isMinimized)"
    }
}
