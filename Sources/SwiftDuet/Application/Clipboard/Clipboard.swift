import Foundation

// MARK: - Clipboard

/// The system's clipboard, where the user copies and pastes, shared with every other application.
///
/// There is one clipboard, ``shared``, which holds text, an image or files, as the platforms have in common. It doesn't
/// depend on any window: a ``Window`` or a ``StatusItem`` uses it from its own code, and the page through an
/// `@Invocable` method.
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
/// Writing replaces what the clipboard had, whatever it was, and returns at once. Reading waits for the answer, because
/// on Linux it comes asynchronously, and on Windows another application may hold the clipboard for a moment. A read
/// made after a write sees what was written.
///
/// What a file manager copies, such as the Finder or Windows's Explorer, is files, which ``fileURLs()`` reads. The
/// platforms add other things to them, such as the files' names as text on macOS and their icon as an image, or their
/// paths as text on Linux, so while the clipboard has files, ``text()`` and ``pngImage()`` return `nil` on every
/// platform, and copying a file means the same everywhere.
///
/// Using the clipboard before ``Desktop/run()`` is a programming error: on Windows and Linux, it lives on the thread
/// that the application starts. Use it from ``DesktopDelegate/didFinishLaunching()`` on. Afterwards, reading returns
/// `nil` and writing does nothing.
///
/// Each platform has its own rules about reading the clipboard, which apply to the application as to any other: on
/// macOS, the system may ask the user before an application reads what another one copied, without the user pasting; on
/// Linux with Wayland, an application that doesn't have the keyboard's focus can't read the clipboard, and reading
/// returns `nil`. So read it when the user asks, such as after choosing Paste or clicking a button in the page.
///
/// On Linux, what the application copied leaves the clipboard when the application terminates, unless the desktop has a
/// clipboard manager that keeps it. On macOS and Windows, it stays.
@MainActor
public final class Clipboard {
    /// The system's clipboard.
    public static let shared = Clipboard(native: NativeClipboard(), isAvailable: { Desktop.shared.isRunning })

    /// The platform's clipboard.
    private let native: NativeClipboard

    /// Whether the clipboard can be used: whether the application runs.
    private let isAvailable: @MainActor () -> Bool

    /// Whether using the clipboard before the application runs has been reported, which is done once.
    private var hasReportedUse = false

    /// Creates a clipboard over the platform's, which can be used while `isAvailable` says so.
    ///
    /// - Parameters:
    ///   - native: The platform's clipboard.
    ///   - isAvailable: Whether the clipboard can be used; using it otherwise is a programming error.
    init(native: NativeClipboard, isAvailable: @escaping @MainActor () -> Bool) {
        self.native = native
        self.isAvailable = isAvailable
    }

    /// Returns the clipboard's text.
    ///
    /// Text that another application copied in a richer form, such as a styled document, is usually there as plain text
    /// too, which is what this method reads.
    ///
    /// ```swift
    /// if let pasted = await Clipboard.shared.text() {
    ///     note.append(pasted)
    /// }
    /// ```
    ///
    /// - Returns: The text, or `nil` if the clipboard has none, has files, or can't be read.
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

    /// Puts text in the clipboard, in place of what it had.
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
    /// An image that another application copied in another format, such as TIFF on macOS or a bitmap on Windows, is
    /// converted to PNG. On Windows, a bitmap of 32 bits whose alpha channel is all zero, as many applications write
    /// them, is taken as opaque.
    ///
    /// ```swift
    /// if let png = await Clipboard.shared.pngImage() {
    ///     try png.write(to: destination)
    /// }
    /// ```
    ///
    /// - Returns: The image in PNG, or `nil` if the clipboard has none, has files, or can't be read.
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

    /// Puts an image in the clipboard, in place of what it had.
    ///
    /// The image is given in PNG, which the clipboard offers as it is and in the platform's other usual format, so that
    /// the applications that don't read PNG can paste it too: TIFF on macOS, a bitmap with an alpha channel on Windows,
    /// and on Linux the formats that GTK offers.
    ///
    /// ```swift
    /// Clipboard.shared.setPNGImage(try Data(contentsOf: chartURL))
    /// ```
    ///
    /// Bytes that don't start as a PNG image does are a programming error, and the clipboard is left as it was. An
    /// image that starts as one, but which the platform can't decode, leaves it as it was too, with a warning in the
    /// log.
    ///
    /// - Parameter png: The bytes of a PNG image.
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

    /// Returns the files in the clipboard, as a file manager copies them.
    ///
    /// A file that was cut, on the platforms where a file manager can cut, is read as if it had been copied.
    ///
    /// ```swift
    /// for url in await Clipboard.shared.fileURLs() ?? [] {
    ///     try FileManager.default.copyItem(at: url, to: folder.appending(path: url.lastPathComponent))
    /// }
    /// ```
    ///
    /// - Returns: The files' URLs, in order, or `nil` if the clipboard has none or can't be read.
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

    /// Puts files in the clipboard, in place of what it had, as a file manager copies them, so that the user can paste
    /// them in one.
    ///
    /// ```swift
    /// Clipboard.shared.setFileURLs([exportedURL])
    /// ```
    ///
    /// No files, or a URL that isn't a file URL, are a programming error, and the clipboard is left as it was.
    ///
    /// - Parameter urls: The files' URLs.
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

    /// Empties the clipboard, whatever it has, even if another application put it there.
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

    /// The first bytes of every PNG image.
    static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// Whether the clipboard can be used; if it can't, reports the programming error the first time.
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

/// What the clipboard has, of the kinds that SwiftDuet reads and writes.
enum ClipboardContent: Sendable, Equatable {
    /// Text.
    case text(String)
    /// An image, as the bytes of a PNG image.
    case pngImage(Data)
    /// Files, as a file manager copies them.
    case files([URL])

    /// A kind of content to read.
    enum Kind: Sendable {
        case text
        case pngImage
        case files
    }
}
