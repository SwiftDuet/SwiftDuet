// MARK: - ApplicationMenuBar

/// The application's menu bar on Windows and Linux, where a window shows it: the first one attached.
@MainActor
struct ApplicationMenuBar {
    /// The menu bar, or `nil` if the application has none.
    var bar: ResolvedMenuBar?
    /// The window that shows it. Retained weakly so that detaching and reattaching restores the menu bar in that
    /// window.
    private(set) weak var window: Window?

    /// Makes a window that is being attached the one that shows the menu bar, if no other window is attached. A status
    /// item's window neither shows it nor counts.
    mutating func windowWillAttach(_ window: Window) {
        guard window.statusItem == nil else {
            return
        }
        if !Desktop.shared.windows.contains(where: { $0 !== window && $0.isAttached && $0.statusItem == nil }) {
            self.window = window
        }
    }

    /// Returns the menu bar if `window` is the one that shows it (when it lacks its own), or `nil` otherwise.
    func bar(in window: Window) -> ResolvedMenuBar? {
        self.window === window ? bar : nil
    }
}
