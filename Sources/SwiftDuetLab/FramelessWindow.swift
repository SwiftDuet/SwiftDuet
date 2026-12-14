import Foundation
import SwiftDuet

/// The window in which to try a window without a frame that the user resizes by its edges and corners.
///
/// The page fills the window, and its header is a drag region, by which the user moves the window. The page shows the
/// size of the content area, which follows ``didResize(to:)``, so dragging an edge shows at once that the window
/// resizes. On Linux, a window without a frame has no edges to resize it by.
@Exposed("Web/FramelessWindow.js")
final class FramelessWindow: Window {
    /// The size of the content area, as the page shows it.
    @Tell var sizeText = ""

    /// The page with the drag region and the size.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "frameless", withExtension: "html")!)
    }

    /// Creates the window, without a frame, in the bottom-right corner of the screen.
    init() {
        super.init(
            title: "SwiftDuet Lab: Frameless",
            size: Size(width: 360, height: 240),
            position: .bottomRight,
            configuration: .normal.frameless(true).minimumSize(Size(width: 240, height: 160))
        )
        sizeText = Self.text(of: size)
    }

    /// Shows the new size in the page.
    override func didResize(to size: Size) {
        sizeText = Self.text(of: size)
    }

    /// The text of a size, in whole points.
    private static func text(of size: Size) -> String {
        "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }
}
