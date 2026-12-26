import Foundation

// MARK: - Sandbox

/// Tells whether the application runs in Flatpak's sandbox, which lets it reach only some of the session bus's names.
///
/// There, what SwiftDuet otherwise asks of the desktop's services goes through the portals, which every sandbox
/// reaches: notifications (``PortalNotifications``) and secrets (``PortalSecretStore``). GTK does the same by itself
/// for file dialogs and opening links.
enum Sandbox {
    /// Whether the application runs in a Flatpak. The file is there in every one, and only there.
    static let isFlatpak = FileManager.default.fileExists(atPath: "/.flatpak-info")

    /// The identifier by which Flatpak knows the application, or `nil` outside a Flatpak.
    static var applicationID: String? {
        isFlatpak ? ProcessInfo.processInfo.environment["FLATPAK_ID"] : nil
    }
}
