// MARK: - WebProcessGroup

/// A group of windows whose pages share one process of the system's web engine, where the platform can do it.
///
/// Each window's page runs in a process of the web engine, and usually each window has one of its own, which takes tens
/// of megabytes. The windows of a group share one instead, so that each window adds little to the memory that the
/// application takes. ``Desktop`` makes the groups, with ``Desktop/makeWebProcessGroup()``, and a window joins one when
/// it's attached, with ``Desktop/attach(_:in:)``:
///
/// ```swift
/// let palettes = Desktop.shared.makeWebProcessGroup()
/// Desktop.shared.attach(ColoursWindow(), in: palettes)
/// Desktop.shared.attach(BrushesWindow(), in: palettes)
/// ```
///
/// The first window of a group that is attached starts a process, and the others share the process of a window of the
/// group that is attached. `Desktop` keeps a group in ``Desktop/webProcessGroups`` while it has windows. When the last
/// one closes, the group has no process left, and the next window attached in it starts another.
///
/// Pages that share a process share its thread too: a long script in one page holds up the others, and if the process
/// ends, every page in it is gone until it loads again. Group the windows that are light and that come and go together,
/// such as the palettes of an application, and leave each window with heavy work a process of its own. A page of
/// another site, such as an ``ExternalPage``'s, has a process of its own all the same, because WebKit doesn't keep the
/// pages of different sites in one process.
///
/// On Linux, the windows of a group share a process of WebKitGTK, as its `related-view` does: in a test, each window
/// with a page of its own took about 47 MB, and each window of a group about 2 MB. On macOS, WebKit can share one only
/// through a private API, so the windows of a group share a process only when the `ApplePrivateAPIs` trait of the
/// SwiftDuet package is enabled, as with ``WindowConfiguration/transparent(_:)``: in a test, each of three palettes
/// with a page of its own took about 15 MB, and the three in a group about 20 MB together. Without the trait, each
/// window has a process of its own, with a warning in the log in debug builds. On Windows, WebView2 doesn't let an
/// application choose the process of a webview, so each window has one of its own, with a warning in the log in debug
/// builds.
@MainActor
public final class WebProcessGroup {
    /// Creates a group without windows. Only ``Desktop`` makes groups.
    init() {
    }
}
