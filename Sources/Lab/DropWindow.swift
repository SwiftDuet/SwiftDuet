import Foundation
import SwiftDuet

/// Demonstration window for files dropped on the page's drop zones, with ``WindowConfiguration/acceptsFileDrops(_:)``.
///
/// The page has two zones, `documents` and `images`, which `data-be-drop-active` highlights under a drag that carries
/// files, and lists the files dropped on each, newest first.
@Exposed("Web/DropWindow.js")
final class DropWindow: Window {
    /// The files dropped on the zones, newest first, each as its zone's name and its path.
    @Tell var drops: [String] = []

    /// HTML page with the drop zones and the list of dropped files.
    override var page: any Page {
        LocalPage(lab: "drop")
    }

    /// Creates the window, which accepts file drops, positioned beside `window`.
    init(beside window: Window) {
        super.init(
            title: "SwiftDuet Lab: Dropped files",
            size: Size(width: 460, height: 420),
            position: .beside(window, .rightTop, spacing: 16),
            configuration: .normal.acceptsFileDrops(true)
        )
    }

    /// Adds the dropped files to the top of the list, with the zone they were dropped on.
    override func didDropFiles(_ urls: [URL], on zone: String) {
        drops = urls.map { "\(zone): \($0.path)" } + drops
    }

    /// Empties the list of dropped files.
    @Invocable func clear() {
        drops = []
    }
}
