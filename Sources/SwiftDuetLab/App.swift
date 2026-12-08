import SwiftDuet

/// Attaches the lab's window when the application starts.
@MainActor
final class LabDelegate: DesktopDelegate {
    /// The window in which to try the dialogs.
    let dialogs = DialogsWindow()

    /// Attaches the window, which shows itself when its page loads.
    func didFinishLaunching() {
        Desktop.shared.attach(dialogs)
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
