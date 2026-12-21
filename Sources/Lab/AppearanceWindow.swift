import Foundation
import SwiftDuet

/// Demonstration window for ``Desktop/appearance``, showing it beside the page's own `prefers-color-scheme`.
///
/// Its log shows, in the order they arrive, the delegate's ``DesktopDelegate/didChangeAppearance(to:)`` (which
/// ``LabDelegate`` passes on), this window's ``Window/didChangeAppearance(to:)``, and each change of the page's
/// `prefers-color-scheme`, so that a page that disagrees with SwiftDuet shows at once.
@Exposed("Web/AppearanceWindow.js")
final class AppearanceWindow: LogWindow {
    /// The name of ``Desktop/appearance``, `light` or `dark`.
    @Tell var appearance: String = AppearanceWindow.name(of: Desktop.shared.appearance)

    /// HTML page showing both appearances and the event log.
    override var page: any Page {
        LocalPage(lab: "appearance")
    }

    /// Creates the window positioned beside `window`.
    init(beside window: Window) {
        super.init(
            title: "SwiftDuet Lab: Appearance",
            size: Size(width: 480, height: 440),
            position: .beside(window, .belowLeft, spacing: 16)
        )
    }

    /// Logs the change and shows the new appearance.
    override func didChangeAppearance(to appearance: Appearance) {
        log("Window.didChangeAppearance(to: .\(Self.name(of: appearance)))")
        self.appearance = Self.name(of: appearance)
    }

    /// Logs a change of the page's `prefers-color-scheme`, which the page reports.
    @Invocable func pageDidChangeColorScheme(to scheme: String) {
        log("page: prefers-color-scheme is \(scheme)")
    }

    /// The name of `appearance`, as Swift writes its case.
    static func name(of appearance: Appearance) -> String {
        switch appearance {
        case .light:
            "light"
        case .dark:
            "dark"
        @unknown default:
            "\(appearance)"
        }
    }
}
