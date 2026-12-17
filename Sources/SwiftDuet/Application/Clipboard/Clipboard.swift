import Foundation

// MARK: - Clipboard

/// Cross-platform wrapper around the system clipboard for reading and writing text, PNG images, or file URLs.
///
/// Use ``shared`` from any ``Window``, ``StatusItem``, or `@Invocable` method.
///
/// ```swift
/// @Exposed("Sources/Frontend/generated/Note.ts")
/// final class NoteWindow: Window {
///     @Tell var text = ""
///
///     @Invocable func copy() {
///         Clipboard.shared.setText(text)
///     }
///
///     @Invocable func paste() {
///         Task {
///             if let pasted = await Clipboard.shared.text() {
///                 text += pasted
///             }
///         }
///     }
/// }
/// ```
///
/// Writes replace existing clipboard contents synchronously; reads are asynchronous (to support Linux Wayland/GTK async
/// reads and Windows clipboard lock contention) and observe prior writes.
///
/// File manager copies (such as from Finder or Windows Explorer) expose file URLs via ``fileURLs()``. Because platforms
/// often attach fallback text or icon previews alongside copied files, ``text()`` and ``pngImage()`` intentionally
/// return `nil` while files are present on the clipboard.
///
/// Accessing the clipboard before ``Desktop/run()`` logs a programming error (Windows and Linux require their clipboard
/// threads to be running); use it from ``DesktopDelegate/didFinishLaunching()`` onwards.
///
/// OS restrictions still apply: macOS may prompt users before allowing background reads from other apps, and Wayland
/// returns `nil` when reading without keyboard focus—read in response to direct user actions such as Paste or button
/// clicks. On Linux, copied items persist after exit only if the desktop environment runs a clipboard manager.
@MainActor
public final class Clipboard {
    /// Shared system clipboard instance.
    public static let shared = Clipboard(native: NativeClipboard(), isAvailable: { Desktop.shared.isRunning })

    /// Platform clipboard implementation.
    private let native: NativeClipboard

    /// Returns whether clipboard access is permitted (i.e. application is running).
    private let isAvailable: @MainActor () -> Bool

    /// Ensures using the clipboard before launch is logged as a programming error at most once.
    private var hasReportedUse = false

    /// Creates a clipboard instance backed by `native`, enabled when `isAvailable` returns `true`.
    ///
    /// - Parameters:
    ///   - native: Platform clipboard backend.
    ///   - isAvailable: Availability predicate; calls when `false` trigger a programming error.
    init(native: NativeClipboard, isAvailable: @escaping @MainActor () -> Bool) {
        self.native = native
        self.isAvailable = isAvailable
    }

    /// Reads plain text from the clipboard (extracting plain-text representations of rich-text copies when present).
    ///
    /// ```swift
    /// if let pasted = await Clipboard.shared.text() {
    ///     note.append(pasted)
    /// }
    /// ```
    ///
    /// - Returns: Clipboard text, or `nil` if unavailable, empty, or holding files.
    public func text() async -> String? {
        guard canUse() else {
            return nil
        }
        switch await native.read(.text) {
        case let .text(text):
            return text
        default:
            return nil
        }
    }

    /// Writes plain text to the clipboard, replacing any previous contents.
    ///
    /// ```swift
    /// Clipboard.shared.setText(identifier.uuidString)
    /// ```
    ///
    /// - Parameter text: The text.
    public func setText(_ text: String) {
        guard canUse() else {
            return
        }
        native.write(.text(text))
    }

    /// Returns the clipboard's image, as the bytes of a PNG image.
    ///
    /// Converts images copied from other formats (such as TIFF on macOS or DIB bitmaps on Windows) to PNG. On Windows,
    /// 32-bit bitmaps whose alpha channel is entirely zero are treated as opaque.
    ///
    /// ```swift
    /// if let png = await Clipboard.shared.pngImage() {
    ///     try png.write(to: destination)
    /// }
    /// ```
    ///
    /// - Returns: PNG image data, or `nil` if unavailable, empty, or holding files.
    public func pngImage() async -> Data? {
        guard canUse() else {
            return nil
        }
        switch await native.read(.pngImage) {
        case let .pngImage(png):
            return png
        default:
            return nil
        }
    }

    /// Writes a PNG image to the clipboard, replacing any previous contents.
    ///
    /// Also advertises platform-native image formats so apps that do not read PNG directly can paste it (TIFF on macOS,
    /// BGRA bitmap on Windows, and GDK texture formats on Linux).
    ///
    /// ```swift
    /// Clipboard.shared.setPNGImage(try Data(contentsOf: chartURL))
    /// ```
    ///
    /// Non-PNG data logs a programming error and leaves the clipboard unchanged; invalid PNG payloads log a warning.
    ///
    /// - Parameter png: PNG image bytes.
    public func setPNGImage(_ png: Data) {
        guard canUse() else {
            return
        }
        guard png.starts(with: Self.pngSignature) else {
            programmingError("Clipboard.setPNGImage(_:) was given \(png.count) bytes that aren't a PNG image")
            return
        }
        native.write(.pngImage(png))
    }

    /// Reads file URLs from the clipboard (including cut files on platforms supporting file-cut semantics).
    ///
    /// ```swift
    /// for url in await Clipboard.shared.fileURLs() ?? [] {
    ///     try FileManager.default.copyItem(at: url, to: folder.appending(path: url.lastPathComponent))
    /// }
    /// ```
    ///
    /// - Returns: File URLs in order, or `nil` if unavailable or no files are present.
    public func fileURLs() async -> [URL]? {
        guard canUse() else {
            return nil
        }
        switch await native.read(.files) {
        case let .files(urls):
            return urls
        default:
            return nil
        }
    }

    /// Writes file URLs to the clipboard for pasting in a file manager, replacing any previous contents.
    ///
    /// ```swift
    /// Clipboard.shared.setFileURLs([exportedURL])
    /// ```
    ///
    /// Empty arrays or non-file URLs log a programming error and leave the clipboard unchanged.
    ///
    /// - Parameter urls: File URLs to copy.
    public func setFileURLs(_ urls: [URL]) {
        guard canUse() else {
            return
        }
        guard !urls.isEmpty else {
            programmingError("Clipboard.setFileURLs(_:) was given no files; use clear() to empty the clipboard")
            return
        }
        if let url = urls.first(where: { !$0.isFileURL }) {
            programmingError("Clipboard.setFileURLs(_:) was given \(url), which isn't a file URL")
            return
        }
        native.write(.files(urls))
    }

    /// Clears the clipboard regardless of which application placed its current contents.
    ///
    /// ```swift
    /// Clipboard.shared.setText(password)
    /// try await Task.sleep(for: .seconds(60))
    /// Clipboard.shared.clear()
    /// ```
    public func clear() {
        guard canUse() else {
            return
        }
        native.write(nil)
    }

    /// Standard 8-byte PNG file header signature.
    static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// Returns whether the clipboard is usable, logging a programming error once if accessed prematurely.
    private func canUse() -> Bool {
        if isAvailable() {
            return true
        }
        if !hasReportedUse {
            hasReportedUse = true
            programmingError(
                "The clipboard was used before Desktop.shared.run(); use it from the delegate's didFinishLaunching() on"
            )
        }
        return false
    }
}

// MARK: - ClipboardContent

/// Normalised clipboard payload exchanged between ``Clipboard`` and platform backends.
enum ClipboardContent: Sendable, Equatable {
    /// Plain UTF-8 text.
    case text(String)
    /// Encoded PNG image bytes.
    case pngImage(Data)
    /// File URLs copied from a file manager.
    case files([URL])

    /// Requested content type for clipboard reads.
    enum Kind: Sendable {
        case text
        case pngImage
        case files
    }
}
