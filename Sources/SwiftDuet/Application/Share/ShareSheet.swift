import Foundation

// MARK: - ShareSheet

/// Content to hand over to other applications through the system's share sheet.
///
/// Choose what to share in Swift, refine it with modifiers, and present it via ``Window/present(_:)-(ShareSheet)``:
///
/// ```swift
/// @Invocable func shareReport() {
///     Task {
///         await present(.share(.file(reportURL), .text("The report for March")).title("March report"))
///     }
/// }
/// ```
///
/// | Platform | Share sheet |
/// |---|---|
/// | macOS | `NSSharingServicePicker`, next to ``anchor`` |
/// | Windows | The share window of Windows 10, version 2004, or later, over the window |
/// | Linux | None: ``isAvailable`` is `false` |
///
/// Linux has no share sheet shared by its desktops, so check ``isAvailable`` and leave the button out of the page where
/// there's none:
///
/// ```swift
/// @Tell var canShare: Bool = ShareSheet.isAvailable
/// ```
///
/// The system decides which destinations it offers from the kinds of the items; mixing kinds may leave out the
/// destinations that take only one of them.
///
/// - Note: On macOS, sandboxed apps can only share the files that they can read.
public struct ShareSheet: Sendable, Hashable {
    /// Items to share, in order.
    public let items: [ShareItem]

    /// Title of what is shared, or `nil` for the default (see ``title(_:)``).
    public var title: String?

    /// Area of the page from which the sheet opens, or `nil` for the default (see ``anchor(_:)``).
    public var anchor: Rect?

    /// Creates a share sheet for `items` with the default title and anchor.
    private init(_ items: [ShareItem]) {
        self.items = items
    }

    /// Whether this system has a share sheet.
    ///
    /// Always `true` on macOS and always `false` on Linux. On Windows, `true` from Windows 10, version 2004, unless the
    /// system says that it can't share. The value doesn't change while the application runs.
    public static var isAvailable: Bool {
        NativeShareSheet.isAvailable
    }

    // MARK: Presets

    /// Creates a share sheet for one or more items.
    ///
    /// ```swift
    /// await present(.share(.link(URL(string: "https://example.com/albums/42")!)))
    /// ```
    ///
    /// - Parameter items: Items to share.
    /// - Returns: Configured share sheet.
    public static func share(_ items: ShareItem...) -> ShareSheet {
        .init(items)
    }

    /// Creates a share sheet for an array of items.
    ///
    /// ```swift
    /// await present(.share(selectedPhotos.map { .file($0.url) }))
    /// ```
    ///
    /// - Parameter items: Items to share; an empty array is a programming error when the sheet is presented.
    /// - Returns: Configured share sheet.
    public static func share(_ items: [ShareItem]) -> ShareSheet {
        .init(items)
    }

    // MARK: Modifiers

    /// Returns a copy with a title for what is shared.
    ///
    /// Windows requires one, and gets the name of the first file, or else the window's title, without it. It hands the
    /// title over with the content to the application that the user chooses, but its share window may not show it. On
    /// macOS, it's the subject for the destinations that have one, such as Mail.
    ///
    /// - Parameter title: Title, or `nil` for the default.
    /// - Returns: Updated share sheet copy.
    public func title(_ title: String?) -> ShareSheet {
        var sheet = self
        sheet.title = title
        return sheet
    }

    /// Returns a copy that opens from an area of the page, usually the button that the user clicked.
    ///
    /// The area is in the coordinates of `getBoundingClientRect()`. Without one, or if it's out of the page's visible
    /// area, the sheet opens from the pointer, or from the middle of the page if the pointer is elsewhere.
    ///
    /// ```js
    /// button.onclick = () => {
    ///     const { x, y, width, height } = button.getBoundingClientRect()
    ///     AlbumWindow.share(x, y, width, height)
    /// }
    /// ```
    ///
    /// Ignored on Windows, which places the share window itself.
    ///
    /// - Parameter anchor: Area of the page, or `nil` for the default.
    /// - Returns: Updated share sheet copy.
    public func anchor(_ anchor: Rect?) -> ShareSheet {
        var sheet = self
        sheet.anchor = anchor
        return sheet
    }
}

// MARK: - ShareItem

/// Something that a ``ShareSheet`` shares.
public enum ShareItem: Sendable, Hashable {
    /// Plain text.
    case text(String)

    /// Address of a web page, with the scheme `http` or `https` (others log a programming error and aren't shared).
    case link(URL)

    /// File URL of an existing file that isn't a directory (URLs that aren't file URLs log a programming error and
    /// aren't shared).
    case file(URL)
}

// MARK: - ShareOutcome

/// Result of presenting a ``ShareSheet``.
public enum ShareOutcome: Sendable, Hashable {
    /// The user chose a destination, which received the items.
    ///
    /// It doesn't mean that they were delivered: the user can still give up in the destination, such as by discarding
    /// an
    /// email, and the systems don't always tell.
    case shared

    /// User dismissed the sheet, or it was suppressed because a dialog was open.
    case cancelled

    /// Sheet could not be shown, or an item can't be shared (details are logged).
    case failed

    /// This system has no share sheet (``ShareSheet/isAvailable`` is `false`).
    case unavailable
}

// MARK: - Checks

extension ShareSheet {
    /// Checks the items before the sheet is shown.
    ///
    /// Mistakes in the code log a programming error on every platform, also where there's no share sheet, so that they
    /// don't wait for another platform to show.
    ///
    /// - Parameters:
    ///   - windowName: Name of the window's class, for the messages.
    ///   - isAvailable: Whether the system has a share sheet.
    /// - Returns: Outcome that prevents the sheet from being shown, or `nil` if it can be.
    func refusal(windowName: String, isAvailable: Bool = Self.isAvailable) -> ShareOutcome? {
        guard !items.isEmpty else {
            programmingError("\(windowName): a share sheet needs something to share, but received no items")
            return .failed
        }
        for item in items {
            switch item {
            case .text:
                break
            case let .link(url):
                guard ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else {
                    programmingError("\(windowName): a link to share needs an http or https URL, but received \(url)")
                    return .failed
                }
            case let .file(url):
                guard url.isFileURL else {
                    programmingError("\(windowName): a file to share needs a file URL, but received \(url)")
                    return .failed
                }
            }
        }
        guard isAvailable else {
            SDLogger.swiftDuet.warning("\(windowName) can't share: this system has no share sheet")
            return .unavailable
        }
        for file in files {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else {
                let reason = isDirectory.boolValue ? "it's a directory" : "it doesn't exist"
                SDLogger.swiftDuet.warning("\(windowName) can't share \(file.path): \(reason)")
                return .failed
            }
        }
        return nil
    }

    /// Files to share, in order.
    var files: [URL] {
        items.compactMap { item in
            guard case let .file(url) = item else {
                return nil
            }
            return url
        }
    }

    /// Title for the systems that need one: ``title``, the name of the first file, the window's title or the
    /// application's name, whichever comes first and isn't empty.
    ///
    /// - Parameter windowTitle: Title of the window that shares.
    /// - Returns: Title, which is never empty.
    func resolvedTitle(windowTitle: String) -> String {
        [title, files.first?.lastPathComponent, windowTitle, ProcessInfo.processInfo.processName]
            .compactMap(\.self)
            .first { !$0.isEmpty } ?? "SwiftDuet"
    }

    /// The items for a system whose sheet takes one text and one link: the texts, one per line, and the link. Several
    /// links go with the texts instead, so that none is lost.
    var textAndLink: (text: String?, link: URL?) {
        var texts: [String] = []
        var links: [URL] = []
        for item in items {
            switch item {
            case let .text(text): texts.append(text)
            case let .link(url): links.append(url)
            case .file: break
            }
        }
        if links.count > 1 {
            texts += links.map(\.absoluteString)
        }
        return (texts.isEmpty ? nil : texts.joined(separator: "\n"), links.count == 1 ? links[0] : nil)
    }
}
