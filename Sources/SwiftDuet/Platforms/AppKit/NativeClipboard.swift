import AppKit

// MARK: - NativeClipboard

/// The clipboard on macOS: a pasteboard of AppKit's, the general one unless the tests give one of their own.
///
/// An image is written in PNG and in TIFF, which some applications read instead, and read from either. Files are file
/// URLs, one item each, as the Finder copies them.
@MainActor
final class NativeClipboard {
    /// The pasteboard.
    private let pasteboard: NSPasteboard

    /// Creates the clipboard of a pasteboard.
    ///
    /// - Parameter pasteboard: The pasteboard; the general one, which the user copies to, by default.
    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    /// Reads the files in the pasteboard if it has any, or else the content of a kind, if it has it.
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

    /// Replaces what the pasteboard has with some content, or empties it. An image that can't be decoded leaves the
    /// pasteboard as it was, with a warning in the log.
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

    /// The pasteboard's image in PNG, converted from TIFF if it has only that, or `nil`.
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
