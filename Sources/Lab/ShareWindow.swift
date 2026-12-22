import Foundation
import SwiftDuet

/// Demonstration window for ``ShareSheet``: shares texts, links and files from the button that the user clicks, and
/// logs
/// the outcomes.
@Exposed("Web/ShareWindow.js")
final class ShareWindow: LogWindow {
    /// Whether this system has a share sheet.
    @Tell var isAvailable: Bool = ShareSheet.isAvailable
    /// Names of the files that ``chooseFiles()`` chose.
    @Tell var fileNames: [String] = []

    /// Files to share.
    private var files: [URL] = [] {
        didSet {
            fileNames = files.map(\.lastPathComponent)
        }
    }

    /// Sheet being awaited, if any.
    private var sharing: Task<Void, Never>?

    /// HTML page hosting the sharing controls and event log.
    override var page: any Page {
        LocalPage(lab: "share")
    }

    /// Creates the window positioned beside `window`.
    init(beside window: Window) {
        super.init(
            title: "SwiftDuet Lab: Share",
            size: Size(width: 560, height: 620),
            position: .beside(window, .belowLeft, spacing: 16)
        )
        defer {
            files = [Bundle.module.url(forResource: "ticket", withExtension: "png")].compactMap(\.self)
        }
    }

    /// Lets the user choose the files to share.
    @Invocable func chooseFiles() {
        Task {
            let chosen = await present(.openFiles)
            if !chosen.isEmpty {
                files = chosen
            }
        }
    }

    /// Shares what the page has selected.
    ///
    /// - Parameters:
    ///   - text: Text to share, or an empty one for none.
    ///   - link: Address to share, or an empty one for none.
    ///   - includesFiles: Whether to share the chosen files.
    ///   - title: Title, or an empty one for the default.
    ///   - anchor: Edges of the button, as `[x, y, width, height]`, or `null` for the default.
    @Invocable func share(text: String, link: String, includesFiles: Bool, title: String, anchor: [Double]?) {
        var items: [ShareItem] = text.isEmpty ? [] : [.text(text)]
        if let url = URL(string: link), !link.isEmpty {
            items.append(.link(url))
        }
        if includesFiles {
            items += files.map { .file($0) }
        }
        guard !items.isEmpty else {
            log("Nothing to share")
            return
        }
        let sheet = ShareSheet.share(items)
            .title(title.isEmpty ? nil : title)
            .anchor(anchor.map { Rect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) })
        sharing = Task {
            await log("present(.share(…)) of \(items.count) → .\(present(sheet))")
        }
    }

    /// Cancels the task that awaits the sheet after a while, so that it can be seen going away.
    @Invocable func cancelSoon() {
        log("The sheet will be cancelled in 3 seconds")
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            sharing?.cancel()
        }
    }
}
