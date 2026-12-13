import SwiftDuet

/// Attaches the lab's windows when the application starts.
@MainActor
final class LabDelegate: DesktopDelegate {
    /// The window in which to try the dialogs.
    let dialogs = DialogsWindow()
    /// The window in which to try opening URLs in the browser and receiving a redirect on the loopback address.
    lazy var browser = BrowserWindow(beside: dialogs)
    /// The window without a frame, in which to try resizing it by its edges and corners.
    let frameless = FramelessWindow()

    /// Attaches the windows, which show themselves when their pages load.
    func didFinishLaunching() {
        Desktop.shared.attach(dialogs)
        Desktop.shared.attach(browser)
        Desktop.shared.attach(frameless)
    }
}

/// An application in which to try SwiftDuet's features by hand.
@main
struct SwiftDuetLab {
    /// Runs the application.
    @MainActor
    static func main() {
        Desktop.shared.delegate = LabDelegate()
        Desktop.shared.run()
    }
}
