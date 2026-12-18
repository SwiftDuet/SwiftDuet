import Foundation
import SwiftDuet

/// Launcher window providing buttons to open each of the lab's feature demonstration windows.
///
/// Each child window is created lazily when first requested, attached if closed or unattached, or brought to the front
/// if already attached.
@Exposed("Web/StartWindow.js")
final class StartWindow: Window {
    /// Demonstration window for modal dialogs, file dialogs, and printing.
    private lazy var dialogs = DialogsWindow()
    /// Demonstration window for external URL launching and loopback redirect capture.
    private lazy var browser = BrowserWindow(beside: self)
    /// Demonstration window for frameless edge-and-corner resizing.
    private lazy var frameless = FramelessWindow()
    /// Demonstration window for ``Desktop/secrets``.
    private lazy var secrets = SecretsWindow(beside: self)
    /// Demonstration window for custom frameless window shapes.
    private lazy var shapes = ShapesWindow()
    /// Demonstration window for native overlay views positioned by page layout.
    private lazy var overlays = OverlayWindow()
    /// Demonstration window for the webview opacity of another window.
    private lazy var opacity = OpacityWindow(beside: self)
    /// Demonstration status item whose click opens an ordinary window.
    private lazy var documentStatus = DocumentStatusItem()

    /// HTML page containing the launcher buttons.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "start", withExtension: "html")!)
    }

    /// Creates the launcher window.
    init() {
        super.init(title: "SwiftDuet Lab", size: Size(width: 300, height: 420), position: .topLeft)
    }

    /// Opens the dialogs demonstration window.
    @Invocable func openDialogs() {
        open(dialogs)
    }

    /// Opens the browser and loopback redirect demonstration window.
    @Invocable func openBrowser() {
        open(browser)
    }

    /// Opens the frameless window demonstration.
    @Invocable func openFrameless() {
        open(frameless)
    }

    /// Opens the secrets demonstration window.
    @Invocable func openSecrets() {
        open(secrets)
    }

    /// Opens the window shapes demonstration.
    @Invocable func openShapes() {
        open(shapes)
    }

    /// Opens the native overlays demonstration window.
    @Invocable func openOverlays() {
        open(overlays)
    }

    /// Opens the webview opacity demonstration window.
    @Invocable func openOpacity() {
        open(opacity)
    }

    /// Shows the status item that opens a document window, unless it's already shown.
    @Invocable func openStatusItem() {
        if !documentStatus.isAttached {
            Desktop.shared.attach(documentStatus)
        }
    }

    /// Attaches `window` if unattached, or raises it if already attached.
    private func open(_ window: Window) {
        if window.isAttached {
            window.show()
        }
        else {
            Desktop.shared.attach(window)
        }
    }
}
