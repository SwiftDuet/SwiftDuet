import Foundation
import SwiftDuet

/// Demonstration window for files and images dropped on the page's drop zones, with
/// ``WindowConfiguration/acceptsFileDrops(_:)``.
///
/// The page has two zones, `documents` and `images`, which `data-be-drop-active` highlights under a drag that carries
/// files or an image, lists what was dropped on each, newest first, and shows the last image dropped.
@Exposed("Web/DropWindow.js")
final class DropWindow: Window {
    /// The files and images dropped on the zones, newest first, each as its zone's name and its path, or its type and
    /// size.
    @Tell var drops: [String] = []
    /// The last image dropped, as a `data:` URL, or `nil` before the first.
    @Tell var lastImage: String?

    /// HTML page with the drop zones and the list of dropped files.
    override var page: any Page {
        LocalPage(lab: "drop")
    }

    /// Creates the window, which accepts file drops, positioned beside `window`.
    init(beside window: Window) {
        super.init(
            title: "SwiftDuet Lab: Dropped files",
            size: Size(width: 460, height: 560),
            position: .beside(window, .rightTop, spacing: 16),
            configuration: .normal.acceptsFileDrops(true)
        )
    }

    /// Adds the dropped files to the top of the list, with the zone they were dropped on.
    override func didDropFiles(_ urls: [URL], on zone: String) {
        drops = urls.map { "\(zone): \($0.path)" } + drops
    }

    /// Adds the dropped image to the top of the list, with the zone it was dropped on, and shows it.
    override func didDropImage(_ data: Data, type: String, on zone: String) {
        drops = ["\(zone): an image, \(type), \(data.count) bytes"] + drops
        lastImage = "data:\(type);base64,\(data.base64EncodedString())"
    }

    /// Empties the list of dropped files and images.
    @Invocable func clear() {
        drops = []
        lastImage = nil
    }
}
