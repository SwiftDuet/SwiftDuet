import Foundation
import WindowsLayer

// MARK: - Win32Clipboard

/// Windows's clipboard, which the windows' thread opens.
///
/// Reading waits for the windows' thread, which tries again for a moment while another application holds the clipboard,
/// so call it outside the main actor. Writing returns at once, and is done in order with the reads: a read made after a
/// write sees what was written.
public enum Win32Clipboard {
    /// What the clipboard has, of the kinds that the layer reads and writes.
    public enum Content: Sendable, Equatable {
        /// Text, `CF_UNICODETEXT`.
        case text(String)
        /// An image, as the bytes of a PNG image.
        case png(Data)
        /// Files, `CF_HDROP`, by their paths, such as `C:\Users\Example\notes.txt`.
        case files([String])
    }

    /// A kind of content to read.
    public enum Kind: Sendable {
        case text
        case png
        case files
    }

    /// Reads the clipboard's files, if it has any, or else its content of a kind, if it has it.
    ///
    /// An image in another format than PNG, such as a bitmap, is converted to PNG. A bitmap of 32 bits whose alpha
    /// channel is all zero is taken as opaque.
    ///
    /// - Parameter kind: The kind of content wanted, when the clipboard has no files.
    /// - Returns: The files, or the content of the kind asked for; `nil` if it has neither.
    /// - Throws: ``WindowsError`` if the clipboard can't be read, such as when another application holds it.
    public static func read(_ kind: Kind) throws(WindowsError) -> Content? {
        let layerKind: WLClipboardKind = switch kind {
        case .text: .text
        case .png: .image
        case .files: .files
        }
        var content: Content?
        let result = withUnsafeMutablePointer(to: &content) { content in
            WLClipboardRead(layerKind, receiveContent, content)
        }
        try WindowsError.check(result)
        return content
    }

    /// Replaces the clipboard's content, or empties it.
    ///
    /// An image is put in the clipboard in PNG and as a bitmap, for the applications that don't read PNG. Files are put
    /// in it as a copy, so that Explorer copies them when the user pastes. If the content can't be made, such as an
    /// image that can't be decoded, or the clipboard can't be written, it's left as it was, and the problem is reported
    /// to ``WindowsThread/reportProblems(to:)``'s handler.
    ///
    /// - Parameter content: The content, or `nil` to empty the clipboard.
    public static func write(_ content: Content?) {
        switch content {
        case let .text(text):
            let units = Array(text.utf16) + [0]
            units.withUnsafeBytes { bytes in
                WLClipboardWrite(.text, bytes.baseAddress!, bytes.count)
            }
        case let .png(png):
            // The core gives a PNG image, which is never empty.
            png.withUnsafeBytes { bytes in
                WLClipboardWrite(.image, bytes.baseAddress!, bytes.count)
            }
        case let .files(paths):
            // The types are written out: without them, Swift takes the paths' units for values of another type, of 8
            // bytes.
            let units: [UInt16] = paths.flatMap { path -> [UInt16] in Array(path.utf16) + [0] } + [0]
            units.withUnsafeBytes { bytes in
                WLClipboardWrite(.files, bytes.baseAddress!, bytes.count)
            }
        case nil:
            WLClipboardClear()
        }
    }
}

/// Receives what the layer read from the clipboard, on the calling thread, into a `Win32Clipboard.Content?`.
private func receiveContent(
    _ context: UnsafeMutableRawPointer,
    _ kind: WLClipboardKind,
    _ bytes: UnsafeRawPointer,
    _ length: Int
) {
    let content = context.assumingMemoryBound(to: Win32Clipboard.Content?.self)
    switch kind {
    case .text:
        content.pointee = .text(String(utf16: bytes.assumingMemoryBound(to: UInt16.self)))
    case .image:
        content.pointee = .png(Data(bytes: bytes, count: length))
    case .files:
        let units = UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt16.self), count: length / 2)
        let paths = units.split(separator: 0).map { String(decoding: $0, as: UTF16.self) }
        content.pointee = .files(paths)
    }
}
