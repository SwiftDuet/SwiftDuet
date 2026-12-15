import Foundation
import SwiftDuet

/// The lab's first window, with a button for each of the others.
///
/// It makes each window the first time its button is pressed, and attaches it, or shows it if it's already attached. A
/// window that was closed is attached again.
@Exposed("Web/StartWindow.js")
final class StartWindow: Window {
    /// The window in which to try the dialogs.
    private lazy var dialogs = DialogsWindow()
    /// The window in which to try opening URLs in the browser and receiving a redirect on the loopback address.
    private lazy var browser = BrowserWindow(beside: self)
    /// The window without a frame, in which to try resizing it by its edges and corners.
    private lazy var frameless = FramelessWindow()
    /// The window in which to try keeping secrets with ``Desktop/secrets``.
    private lazy var secrets = SecretsWindow(beside: self)
    /// The window without a frame, in which to try its shapes.
    private lazy var shapes = ShapesWindow()
    /// The window in which to try native views above the page.
    private lazy var overlays = OverlayWindow()

    /// The page with the buttons.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "start", withExtension: "html")!)
    }

    /// Creates the window.
    init() {
        super.init(title: "SwiftDuet Lab", size: Size(width: 300, height: 340), position: .topLeft)
    }

    /// Opens the window in which to try the dialogs.
    @Invocable func openDialogs() {
        open(dialogs)
    }

    /// Opens the window in which to try the browser and the loopback redirect.
    @Invocable func openBrowser() {
        open(browser)
    }

    /// Opens the window without a frame.
    @Invocable func openFrameless() {
        open(frameless)
    }

    /// Opens the window in which to try the secrets.
    @Invocable func openSecrets() {
        open(secrets)
    }

    /// Opens the window with a shape.
    @Invocable func openShapes() {
        open(shapes)
    }

    /// Opens the window with native views above the page.
    @Invocable func openOverlays() {
        open(overlays)
    }

    /// Attaches a window, or shows it if it's already attached.
    private func open(_ window: Window) {
        if window.isAttached {
            window.show()
        }
        else {
            Desktop.shared.attach(window)
        }
    }
}
