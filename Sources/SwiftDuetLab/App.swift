import SwiftDuet

/// Attaches the lab's first window when the application starts.
@MainActor
final class LabDelegate: DesktopDelegate {
    /// The window with a button for each of the others.
    let start = StartWindow()

    /// Attaches the first window, which shows itself when its page loads.
    func didFinishLaunching() {
        Desktop.shared.attach(start)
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
