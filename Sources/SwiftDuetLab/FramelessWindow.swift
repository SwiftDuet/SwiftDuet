import Foundation
import SwiftDuet

/// Demonstration window for a frameless window that supports edge and corner resizing.
///
/// The page fills the entire window, using its header as a drag region for moving the window. The page displays the
/// content area dimensions updated via ``didResize(to:)`` so interactive resizing is immediately visible. On Linux,
/// frameless windows do not support interactive edge resizing.
@Exposed("Web/FramelessWindow.js")
final class FramelessWindow: Window {
    /// Formatted content area dimensions shown on the page.
    @Tell var sizeText = ""

    /// HTML page containing the drag region and live size display.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "frameless", withExtension: "html")!)
    }

    /// Creates the frameless window positioned in the bottom-right corner of the screen.
    init() {
        super.init(
            title: "SwiftDuet Lab: Frameless",
            size: Size(width: 360, height: 240),
            position: .bottomRight,
            configuration: .normal.frameless(true).minimumSize(Size(width: 240, height: 160))
        )
        sizeText = Self.text(of: size)
    }

    /// Updates the displayed content size after a resize.
    override func didResize(to size: Size) {
        sizeText = Self.text(of: size)
    }

    /// Formats `size` as rounded integer points (for example, `"360 × 240"`).
    private static func text(of size: Size) -> String {
        "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }
}
