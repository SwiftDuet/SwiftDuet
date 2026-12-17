import SwiftDuet

/// Attaches the lab's launcher window once the application finishes launching.
@MainActor
final class LabDelegate: DesktopDelegate {
    /// Launcher window containing buttons to open each feature demo window.
    let start = StartWindow()

    /// Attaches the launcher window, which reveals itself once its page finishes loading.
    func didFinishLaunching() {
        Desktop.shared.attach(start)
    }
}

/// Interactive demo application for manually exercising SwiftDuet features.
@main
struct SwiftDuetLab {
    /// Application entry point.
    @MainActor
    static func main() {
        // The application ID also namespaces the keychain/credential entries used by SecretsWindow.
        Desktop.shared.applicationID = "org.swiftduet.SwiftDuetLab"
        Desktop.shared.delegate = LabDelegate()
        Desktop.shared.run()
    }
}
