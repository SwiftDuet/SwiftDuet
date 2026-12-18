import Foundation
import SwiftDuet

/// Status item whose popover isn't kept loaded: a click attaches the window, which appears once its page has loaded,
/// and hiding it closes it, so that its web process ends.
final class PanelStatusItem: StatusItem {
    /// The popover's window.
    private lazy var panel = PanelWindow()

    /// A gauge on macOS, the ticket elsewhere, or the theme's system monitor icon on Linux.
    override var icon: StatusItemIcon {
        .png(Bundle.module.url(forResource: "ticket", withExtension: "png")!)
            .appleSFSymbol("gauge.with.dots.needle.33percent")
            .gtk { $0.themeName = "utilities-system-monitor" }
    }

    /// Says what a click does.
    override var toolTip: String? {
        "SwiftDuet Status Item Lab"
    }

    /// Opened by a secondary click, since the primary click shows the popover.
    override var menu: Menu? {
        Menu {
            MenuItem.quit
        }
    }

    /// The popover's window.
    override var window: Window? {
        panel
    }

    /// Doesn't keep the window attached while it's hidden.
    override var keepsWindowLoaded: Bool {
        false
    }

    /// Notes when the click came, unless it hides the popover, then shows or hides it.
    override func didClick() {
        if !panel.isVisible {
            panel.clickedAt = ProcessInfo.processInfo.systemUptime
        }
        super.didClick()
    }
}
