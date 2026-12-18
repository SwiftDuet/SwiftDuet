import Foundation
import SwiftDuet

/// The status item's popover, which tells its page how long it took to open, from the click to the page loaded.
@Exposed("Web/PanelWindow.js")
final class PanelWindow: Window {
    /// How long the last opening took, from the click to the page loaded, in milliseconds.
    @Tell var openingTime: Double?
    /// How many times the popover has opened since the application launched.
    @Tell var openings = 0
    /// When the click that opens the popover came, in seconds of the system's uptime.
    var clickedAt: TimeInterval?

    /// HTML page with the measurements.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "panel", withExtension: "html")!)
    }

    /// Creates the popover's window.
    init() {
        super.init(title: "SwiftDuet Status Item Lab", size: Size(width: 300, height: 150))
    }

    /// Measures how long the opening took, if a click opened the popover.
    override func didLoad() {
        guard let clickedAt else {
            return
        }
        self.clickedAt = nil
        openingTime = (ProcessInfo.processInfo.systemUptime - clickedAt) * 1000
        openings += 1
    }
}
