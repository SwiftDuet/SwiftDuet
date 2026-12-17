import AppKit

// MARK: - NativeClipboard

/// macOS clipboard backend wrapping `NSPasteboard` (defaulting to `.general`, or a custom pasteboard in tests).
///
/// Images are written in both PNG and TIFF formats for broader application compatibility, and read back from either.
/// File entries map to individual `NSURL` pasteboard items, matching Finder copy operations.
@MainActor
final class NativeClipboard {
    /// Backing AppKit pasteboard.
    private let pasteboard: NSPasteboard

    /// Creates a clipboard wrapper around `pasteboard` (defaults to `.general`).
    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    /// Reads file URLs if present on the pasteboard, or otherwise reads content matching `kind`.
    func read(_ kind: ClipboardContent.Kind) async -> ClipboardContent? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            return .files(urls)
        }
        switch kind {
        case .text:
            return pasteboard.string(forType: .string).map(ClipboardContent.text)
        case .pngImage:
            return readPNGImage().map(ClipboardContent.pngImage)
        case .files:
            return nil
        }
    }

    /// Replaces the pasteboard contents with `content`, or clears it when `nil`. Unreadable PNG data logs a warning and
    /// leaves the pasteboard unchanged.
    func write(_ content: ClipboardContent?) {
        switch content {
        case let .text(text):
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        case let .pngImage(png):
            guard let image = NSBitmapImageRep(data: png), let tiff = image.tiffRepresentation else {
                SDLogger.swiftDuet.warning("The image wasn't put in the clipboard: it can't be decoded")
                return
            }
            let item = NSPasteboardItem()
            item.setData(png, forType: .png)
            item.setData(tiff, forType: .tiff)
            pasteboard.clearContents()
            pasteboard.writeObjects([item])
        case let .files(urls):
            pasteboard.clearContents()
            pasteboard.writeObjects(urls.map { $0 as NSURL })
        case nil:
            pasteboard.clearContents()
        }
    }

    /// Returns PNG image data from the pasteboard, converting from TIFF if no PNG representation is present.
    private func readPNGImage() -> Data? {
        if let png = pasteboard.data(forType: .png) {
            return png
        }
        guard let tiff = pasteboard.data(forType: .tiff), let image = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return image.representation(using: .png, properties: [:])
    }
}
