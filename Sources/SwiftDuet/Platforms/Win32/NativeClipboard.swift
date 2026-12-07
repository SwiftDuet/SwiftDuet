import Foundation
import WindowsLayerBindings

// MARK: - NativeClipboard

/// The clipboard on Windows, which the windows' thread opens.
///
/// A read waits for the windows' thread, outside the main actor, so that the main actor goes on meanwhile. A write is
/// left to the thread, in order with the reads.
@MainActor
final class NativeClipboard {
    /// Creates the clipboard, which does nothing until it's used.
    init() {
    }

    /// Reads the clipboard's files if it has any, or else its content of a kind, if it has it.
    func read(_ kind: ClipboardContent.Kind) async -> ClipboardContent? {
        let layerKind: Win32Clipboard.Kind = switch kind {
        case .text: .text
        case .pngImage: .png
        case .files: .files
        }
        do {
            return try await Self.read(layerKind).map(ClipboardContent.init)
        }
        catch {
            SDLogger.swiftDuet.warning("The clipboard can't be read: \(error)")
            return nil
        }
    }

    /// Replaces what the clipboard has with some content, or empties it.
    func write(_ content: ClipboardContent?) {
        Win32Clipboard.write(content.map(Win32Clipboard.Content.init))
    }

    /// Reads the clipboard on a thread of the concurrent pool, which waits for the windows' thread.
    @concurrent private nonisolated static func read(_ kind: Win32Clipboard.Kind) async throws -> Content? {
        try Win32Clipboard.read(kind)
    }

    /// The layer's content.
    private typealias Content = Win32Clipboard.Content
}

// MARK: - ClipboardContent + Win32

extension ClipboardContent {
    /// The content that the layer read.
    init(_ content: Win32Clipboard.Content) {
        switch content {
        case let .text(text): self = .text(text)
        case let .png(png): self = .pngImage(png)
        case let .files(paths): self = .files(paths.map { URL(fileURLWithPath: $0) })
        }
    }
}

// MARK: - Win32Clipboard.Content + ClipboardContent

extension Win32Clipboard.Content {
    /// The content to give the layer, with the files' paths as Windows writes them.
    init(_ content: ClipboardContent) {
        switch content {
        case let .text(text): self = .text(text)
        case let .pngImage(png): self = .png(png)
        case let .files(urls): self = .files(urls.map(\.windowsPath))
        }
    }
}
