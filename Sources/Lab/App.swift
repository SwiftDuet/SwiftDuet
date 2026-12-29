import SwiftDuet

/// Attaches the lab's launcher window once the application finishes launching, and logs changes of the appearance,
/// responses to notifications and global hotkeys that fail.
@MainActor
final class LabDelegate: DesktopDelegate {
    /// Launcher window containing buttons to open each feature demo window.
    let start = StartWindow()

    /// Attaches the launcher window, which reveals itself once its page finishes loading.
    func didFinishLaunching() {
        Desktop.shared.attach(start)
    }

    /// Logs the change in the appearance window, where it shows before the window's own.
    func didChangeAppearance(to appearance: Appearance) {
        start.appearance.log("DesktopDelegate.didChangeAppearance(to: .\(AppearanceWindow.name(of: appearance)))")
    }

    /// Shows the response in the notifications window.
    func didRespond(to response: UserNotificationResponse) {
        start.notifications.didRespond(to: response)
    }

    /// Shows the failure in the hotkeys window.
    func didFailToRegister(_ hotkey: Hotkey, error: HotkeyError) {
        start.hotkeysWindow.didFailToRegister(hotkey, error: error)
    }
}

/// Interactive demo application for manually exercising SwiftDuet features.
@main
struct Lab {
    /// Application entry point.
    @MainActor
    static func main() {
        // The application ID also namespaces the keychain/credential entries used by SecretsWindow.
        Desktop.shared.applicationID = "org.swiftduet.Lab"
        Desktop.shared.delegate = LabDelegate()
        Desktop.shared.run()
    }
}
