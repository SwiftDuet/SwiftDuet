import Foundation
import SwiftDuet

/// Ordinary window whose webview opacity ``OpacityWindow``'s slider sets.
///
/// Its page has a colored background, so that the window's own background shows where the webview fades.
final class FadedWindow: Window {
    /// HTML page with a colored background.
    override var page: any Page {
        LocalPage(lab: "faded")
    }

    /// Creates the window positioned below `window`.
    init(beside window: Window) {
        super.init(
            title: "SwiftDuet Lab: Faded webview",
            size: Size(width: 360, height: 240),
            position: .beside(window, .belowLeft, spacing: 16)
        )
    }
}
