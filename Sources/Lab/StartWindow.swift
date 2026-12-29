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
    /// Demonstration window for files dropped on the page's drop zones.
    private lazy var drop = DropWindow(beside: self)
    /// Demonstration window for ``Desktop/appearance``, which the delegate also logs to.
    lazy var appearance = AppearanceWindow(beside: self)
    /// Demonstration window for Windows's materials behind the page.
    private lazy var backdrops = BackdropsWindow(beside: self)
    /// Demonstration window for ``Desktop/notifications``, to which the delegate gives the user's responses.
    lazy var notifications = NotificationsWindow(beside: self)
    /// Demonstration window for the system's share sheet.
    private lazy var share = ShareWindow(beside: self)
    /// Demonstration window for hotkeys, to which the delegate gives the global ones that fail.
    lazy var hotkeysWindow = HotkeysWindow(beside: self)
    /// Demonstration window for full screen.
    private lazy var fullScreen = FullScreenWindow(beside: self)
    /// Demonstration status item whose click opens an ordinary window.
    private lazy var documentStatus = DocumentStatusItem()

    /// HTML page containing the launcher buttons.
    override var page: any Page {
        LocalPage(lab: "start")
    }

    /// Creates the launcher window.
    init() {
        super.init(title: "SwiftDuet Lab", size: Size(width: 300, height: 692), position: .topLeft)
    }

    /// Opens the dialogs demonstration window.
    @Invocable func openDialogs() {
        dialogs.open()
    }

    /// Opens the browser and loopback redirect demonstration window.
    @Invocable func openBrowser() {
        browser.open()
    }

    /// Opens the frameless window demonstration.
    @Invocable func openFrameless() {
        frameless.open()
    }

    /// Opens the secrets demonstration window.
    @Invocable func openSecrets() {
        secrets.open()
    }

    /// Opens the window shapes demonstration.
    @Invocable func openShapes() {
        shapes.open()
    }

    /// Opens the native overlays demonstration window.
    @Invocable func openOverlays() {
        overlays.open()
    }

    /// Opens the webview opacity demonstration window.
    @Invocable func openOpacity() {
        opacity.open()
    }

    /// Opens the dropped files demonstration window.
    @Invocable func openDrop() {
        drop.open()
    }

    /// Opens the appearance demonstration window.
    @Invocable func openAppearance() {
        appearance.open()
    }

    /// Opens the system backdrops demonstration window.
    @Invocable func openBackdrops() {
        backdrops.open()
    }

    /// Opens the notifications demonstration window.
    @Invocable func openNotifications() {
        notifications.open()
    }

    /// Opens the share sheet demonstration window.
    @Invocable func openShare() {
        share.open()
    }

    /// Opens the hotkeys demonstration window.
    @Invocable func openHotkeys() {
        hotkeysWindow.open()
    }

    /// Opens the full screen demonstration window.
    @Invocable func openFullScreen() {
        fullScreen.open()
    }

    /// Shows the status item that opens a document window, unless it's already shown.
    @Invocable func openStatusItem() {
        if !documentStatus.isAttached {
            Desktop.shared.attach(documentStatus)
        }
    }
}
