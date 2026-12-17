// MARK: - WebProcessGroup

/// Represents a group of windows whose pages share a single web engine process where supported by the platform.
///
/// Normally each window owns a separate web content process consuming tens of megabytes of RAM. Windows added to the
/// same group share one process instead, reducing per-window memory overhead. Create groups via
/// ``Desktop/makeWebProcessGroup()`` and attach windows using ``Desktop/attach(_:in:)``:
///
/// ```swift
/// let palettes = Desktop.shared.makeWebProcessGroup()
/// Desktop.shared.attach(ColoursWindow(), in: palettes)
/// Desktop.shared.attach(BrushesWindow(), in: palettes)
/// ```
///
/// The first attached window starts the web process, and subsequent windows join it. `Desktop` keeps the group in
/// ``Desktop/webProcessGroups`` while at least one window remains attached; once the last closes, the process ends and
/// future attachments spin up a new one.
///
/// Because grouped pages share one process and execution thread, long scripts in one window block the others and a
/// crash terminates all pages in the group until reloaded. Reserve grouping for lightweight, related windows (such as
/// palettes) and keep heavy windows isolated. Cross-site pages such as ``ExternalPage`` still receive separate
/// processes from WebKit regardless of grouping.
///
/// Platform behaviour:
/// - **Linux**: Shares a WebKitGTK process via `related-view` (~47 MB per standalone page vs ~2 MB per grouped page).
/// - **macOS**: Requires the `ApplePrivateAPIs` package trait (same as ``WindowConfiguration/transparent(_:)``) because
/// public WebKit does not expose process sharing (~15 MB per standalone palette vs ~20 MB combined for three); without
/// the trait, windows run separately and log a debug warning.
/// - **Windows**: WebView2 does not support process sharing; each window creates its own process and logs a debug
/// warning.
@MainActor
public final class WebProcessGroup {
    /// Creates an empty group; instantiated solely by ``Desktop``.
    init() {
    }
}
