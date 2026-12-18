import Foundation
import SwiftDuet

/// Ordinary window whose webview opacity ``OpacityWindow``'s slider sets.
///
/// Its page has a coloured background, so that the window's own background shows where the webview fades.
final class FadedWindow: Window {
    /// HTML page with a coloured background.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "faded", withExtension: "html")!)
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
