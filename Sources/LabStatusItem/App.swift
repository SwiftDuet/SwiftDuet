import SwiftDuet

/// Shows the status item once the application finishes launching.
@MainActor
final class StatusItemLabDelegate: DesktopDelegate {
    /// The application's only interface: an icon whose popover isn't kept loaded.
    let item = PanelStatusItem()

    /// Shows the status item.
    func didFinishLaunching() {
        Desktop.shared.attach(item)
    }
}

/// An application with only a status item, whose popover's page, and the web process that shows it, exist only while
/// the popover is open: to see how much memory the application takes with and without it, and how long the popover
/// takes to open.
@main
struct LabStatusItem {
    /// Application entry point.
    @MainActor
    static func main() {
        Desktop.shared.applicationID = "org.swiftduet.LabStatusItem"
        Desktop.shared.showsDockIcon = false
        Desktop.shared.terminatesAfterLastWindowClosed = false
        Desktop.shared.delegate = StatusItemLabDelegate()
        Desktop.shared.run(prewarmsWebView: false)
    }
}
