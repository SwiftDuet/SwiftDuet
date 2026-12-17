import Foundation
import WindowsLayer

// MARK: - NativeClipboard

/// Windows clipboard integration via the WindowsLayer hub window.
///
/// Reads await the windows thread (which retries briefly if another process holds the clipboard) off the main actor so
/// the UI stays responsive. Writes queue onto the windows thread in FIFO order, so a subsequent read sees prior writes.
@MainActor
final class NativeClipboard {
    /// Creates a clipboard adapter.
    init() {
    }

    /// Reads files from the clipboard if present, or otherwise content of `kind`.
    ///
    /// Non-PNG bitmaps are converted to PNG, and 32-bit bitmaps with an all-zero alpha channel are treated as opaque.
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

    /// Replaces the clipboard contents with `content`, or clears it when `nil`.
    ///
    /// Images are written both as PNG and as a DIB bitmap for apps that do not support PNG. Files are written with a
    /// copy drop effect for Explorer. Invalid images or locked-clipboard errors preserve the previous clipboard
    /// contents and log a warning.
    func write(_ content: ClipboardContent?) {
        switch content {
        case let .text(text):
            let units = Array(text.utf16) + [0]
            units.withUnsafeBytes { WLClipboardWrite(.text, $0.baseAddress!, $0.count) }
        case let .pngImage(png):
            // Core validates that PNG payloads are non-empty.
            png.withUnsafeBytes { WLClipboardWrite(.image, $0.baseAddress!, $0.count) }
        case let .files(urls):
            // Explicit types prevent Swift from inferring `UInt8` element arrays.
            let units: [UInt16] = urls.flatMap { url -> [UInt16] in Array(url.windowsPath.utf16) + [0] } + [0]
            units.withUnsafeBytes { WLClipboardWrite(.files, $0.baseAddress!, $0.count) }
        case nil:
            WLClipboardClear()
        }
    }

    /// Executes the synchronous `WLClipboardRead` call on the concurrent pool.
    @concurrent private nonisolated static func read(_ kind: WLClipboardKind) async throws(WindowsError)
    -> ClipboardContent? {
        var content: ClipboardContent?
        let result = withUnsafeMutablePointer(to: &content) { WLClipboardRead(kind, receiveContent, $0) }
        try WindowsError.check(result)
        return content
    }
}

/// C callback converting read clipboard bytes into a `ClipboardContent?` at `context`.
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
