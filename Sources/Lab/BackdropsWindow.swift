import Foundation
import SwiftDuet

/// Demonstration window for ``WindowConfiguration/systemBackdrop(_:)``, which opens a window with each of Windows's
/// materials, with or without a frame.
///
/// On macOS and Linux, and before Windows 11 version 22H2, the windows open without a material.
@Exposed("Web/BackdropsWindow.js")
final class BackdropsWindow: Window {
    /// HTML page with a button for each material.
    override var page: any Page {
        LocalPage(lab: "backdrops")
    }

    /// Creates the window positioned beside `window`.
    init(beside window: Window) {
        super.init(
            title: "SwiftDuet Lab: System backdrops",
            size: Size(width: 360, height: 220),
            position: .beside(window, .rightTop, spacing: 16)
        )
    }

    /// Opens a new window with the material `name`, `mica`, `micaAlt` or `acrylic`.
    @Invocable func show(_ name: String, isFrameless: Bool) {
        let backdrops: [String: Win32WindowConfiguration.SystemBackdrop] = [
            "mica": .mica,
            "micaAlt": .micaAlt,
            "acrylic": .acrylic,
        ]
        if let backdrop = backdrops[name] {
            Desktop.shared.attach(BackdropWindow(name: name, backdrop: backdrop, isFrameless: isFrameless))
        }
    }
}

/// Window with one of Windows's materials behind its page, which paints no background. Opened by ``BackdropsWindow``.
@Exposed("Web/BackdropWindow.js")
final class BackdropWindow: Window {
    /// The material's name.
    @Tell var name: String

    /// HTML page without a background, whose header drags the window.
    override var page: any Page {
        LocalPage(lab: "backdrop")
    }

    /// Menu bar, to see how the material and Windows's menus look together; a frameless window has no room for it.
    override var menuBar: MenuBar? {
        MenuBar {
            Menu("&File") {
                MenuItem.close
            }
            Menu.edit
        }
    }

    /// Creates the window with `backdrop`, whose `name` the page shows.
    init(name: String, backdrop: Win32WindowConfiguration.SystemBackdrop, isFrameless: Bool) {
        self.name = name
        super.init(
            title: "SwiftDuet Lab: \(name)",
            size: Size(width: 420, height: 280),
            configuration: .normal.frameless(isFrameless).systemBackdrop(backdrop)
        )
    }
}
