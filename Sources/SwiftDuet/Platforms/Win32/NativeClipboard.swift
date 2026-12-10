import Foundation
import WindowsLayer

// MARK: - NativeClipboard

/// The clipboard on Windows, which the windows' thread opens.
///
/// A read waits for the windows' thread, which tries again for a moment while another application holds the clipboard,
/// outside the main actor, so that the main actor goes on meanwhile. A write is left to the thread, in order with the
/// reads: a read made after a write sees what was written.
@MainActor
final class NativeClipboard {
    /// Creates the clipboard, which does nothing until it's used.
    init() {
    }

    /// Reads the clipboard's files if it has any, or else its content of a kind, if it has it.
    ///
    /// An image in another format than PNG, such as a bitmap, is converted to PNG. A bitmap of 32 bits whose alpha
    /// channel is all zero is taken as opaque.
    func read(_ kind: ClipboardContent.Kind) async -> ClipboardContent? {
        let layerKind: WLClipboardKind = switch kind {
        case .text: .text
        case .pngImage: .image
        case .files: .files
        }
        do {
            return try await Self.read(layerKind)
        }
        catch {
            SDLogger.swiftDuet.warning("The clipboard can't be read: \(error)")
            return nil
        }
    }

    /// Replaces what the clipboard has with some content, or empties it.
    ///
    /// An image is put in the clipboard in PNG and as a bitmap, for the applications that don't read PNG. Files are put
    /// in it as a copy, so that Explorer copies them when the user pastes. If the content can't be made, such as an
    /// image that can't be decoded, or the clipboard can't be written, it's left as it was, with a warning.
    func write(_ content: ClipboardContent?) {
        switch content {
        case let .text(text):
            let units = Array(text.utf16) + [0]
            units.withUnsafeBytes { WLClipboardWrite(.text, $0.baseAddress!, $0.count) }
        case let .pngImage(png):
            // The core gives a PNG image, which is never empty.
            png.withUnsafeBytes { WLClipboardWrite(.image, $0.baseAddress!, $0.count) }
        case let .files(urls):
            // The types are written out: without them, Swift takes the paths' units for values of another type, of 8
            // bytes.
            let units: [UInt16] = urls.flatMap { url -> [UInt16] in Array(url.windowsPath.utf16) + [0] } + [0]
            units.withUnsafeBytes { WLClipboardWrite(.files, $0.baseAddress!, $0.count) }
        case nil:
            WLClipboardClear()
        }
    }

    /// Reads the clipboard on a thread of the concurrent pool, which waits for the windows' thread.
    @concurrent private nonisolated static func read(_ kind: WLClipboardKind) async throws(WindowsError)
    -> ClipboardContent? {
        var content: ClipboardContent?
        let result = withUnsafeMutablePointer(to: &content) { WLClipboardRead(kind, receiveContent, $0) }
        try WindowsError.check(result)
        return content
    }
}

/// Receives what the layer read from the clipboard, on the calling thread, into a `ClipboardContent?`.
private func receiveContent(
    _ context: UnsafeMutableRawPointer,
    _ kind: WLClipboardKind,
    _ bytes: UnsafeRawPointer,
    _ length: Int
) {
    let content = context.assumingMemoryBound(to: ClipboardContent?.self)
    switch kind {
    case .text:
        content.pointee = .text(String(utf16: bytes.assumingMemoryBound(to: UInt16.self)))
    case .image:
        content.pointee = .pngImage(Data(bytes: bytes, count: length))
    case .files:
        let units = UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt16.self), count: length / 2)
        let paths = units.split(separator: 0).map { String(decoding: $0, as: UTF16.self) }
        content.pointee = .files(paths.map { URL(fileURLWithPath: $0) })
    }
}
