import Foundation

// MARK: - FileDialog

/// A system dialog in which the user chooses files or directories, described separately for each platform.
///
/// Start from a preset, which says what the user chooses and what the answer is, refine it with modifiers, and show it
/// with ``Window/present(_:)-(FileDialog<Answer>)``, which waits for the answer:
///
/// ```swift
/// @Invocable func openImage() {
///     Task {
///         let images = FileType("Images", extensions: ["png", "jpg", "jpeg"])
///         guard let url = await present(.openFile.types([images])) else {
///             return    // the user cancelled
///         }
///         image = try? Data(contentsOf: url)
///     }
/// }
/// ```
///
/// | Preset | Answer | When the user cancels |
/// |---|---|---|
/// | ``openFile`` | `URL?` | `nil` |
/// | ``openFiles`` | `[URL]` | empty |
/// | ``openDirectory`` | `URL?` | `nil` |
/// | ``openDirectories`` | `[URL]` | empty |
/// | ``saveFile(name:)`` | `URL?` | `nil` |
///
/// A dialog only chooses: it doesn't read or write anything. Dialogs are shown by Swift, never by the page. The page
/// asks for one by invoking a method, as above, and learns only what Swift tells it.
///
/// Like a ``WindowConfiguration``, a dialog holds one set of settings per platform, named after that platform's own
/// API: ``appKit`` for macOS, ``win32`` for Windows and ``gtk`` for Linux. Only the settings of the platform the
/// application runs on are used. Each modifier returns a changed copy, and changes the settings of every platform that
/// can do what it asks. To change a setting that only one platform has, use the modifier named after that platform:
///
/// ```swift
/// let dialog = FileDialog.openDirectory.title("Project").appKit { $0.showsHiddenFiles = true }
/// ```
///
/// - Note: On macOS, an application in the App Sandbox needs the entitlement
///   `com.apple.security.files.user-selected.read-write`, or `read-only` if it only opens files.
public struct FileDialog<Answer: Sendable>: Sendable {
    /// The settings used on macOS.
    public var appKit: AppKitFileDialogConfiguration

    /// The settings used on Windows.
    public var win32: Win32FileDialogConfiguration

    /// The settings used on Linux.
    public var gtk: GTK4FileDialogConfiguration

    /// What the user chooses.
    private let kind: FileDialogKind

    /// Turns the URLs the user chose, none if the dialog was cancelled, into the answer.
    let answer: @Sendable ([URL]) -> Answer

    /// The dialog as the platform sees it, without the type of its answer.
    var request: FileDialogRequest {
        .init(kind: kind, appKit: appKit, win32: win32, gtk: gtk)
    }

    /// Creates a dialog of the given kind, with the settings of a dialog that opens a file.
    fileprivate init(_ kind: FileDialogKind, answer: @escaping @Sendable ([URL]) -> Answer) {
        self.kind = kind
        self.answer = answer
        appKit = AppKitFileDialogConfiguration()
        win32 = Win32FileDialogConfiguration()
        gtk = GTK4FileDialogConfiguration()
    }

    // MARK: Modifiers

    /// Returns a copy with the given title, which tells the user what to choose.
    ///
    /// On macOS, whose file dialogs don't show a title, this sets ``AppKitFileDialogConfiguration/message``, the text
    /// at the top of the dialog. On Windows, it sets ``Win32FileDialogConfiguration/title``; on Linux,
    /// ``GTK4FileDialogConfiguration/title``.
    ///
    /// - Parameter title: The title, or `nil` for the system's own.
    /// - Returns: The changed dialog.
    public func title(_ title: String?) -> FileDialog {
        appKit { $0.message = title }.win32 { $0.title = title }.gtk { $0.title = title }
    }

    /// Returns a copy with the given label on the button that confirms the choice.
    ///
    /// On macOS, this sets ``AppKitFileDialogConfiguration/prompt``; on Windows,
    /// ``Win32FileDialogConfiguration/okButtonLabel``; on Linux, ``GTK4FileDialogConfiguration/acceptLabel``.
    ///
    /// - Parameter label: The label, or `nil` for the system's own, such as Open or Save.
    /// - Returns: The changed dialog.
    public func buttonLabel(_ label: String?) -> FileDialog {
        appKit { $0.prompt = label }.win32 { $0.okButtonLabel = label }.gtk { $0.acceptLabel = label }
    }

    /// Returns a copy that shows the given directory first.
    ///
    /// The user can go to any other directory. On macOS, this sets ``AppKitFileDialogConfiguration/directoryURL``; on
    /// Windows, ``Win32FileDialogConfiguration/folder``; on Linux, ``GTK4FileDialogConfiguration/initialFolder``.
    ///
    /// - Parameter url: The file URL of the directory, or `nil` to let the system choose, usually the last one the user
    /// saw. Another kind of URL is a programming error when the dialog is shown.
    /// - Returns: The changed dialog.
    public func directory(_ url: URL?) -> FileDialog {
        appKit { $0.directoryURL = url }.win32 { $0.folder = url }.gtk { $0.initialFolder = url }
    }

    /// Returns a copy that accepts only files of the given types.
    ///
    /// A dialog that opens files lets the user choose only files of these types. A dialog that saves a file gives it an
    /// extension of the first type, unless the user writes or chooses another. Dialogs that choose directories ignore
    /// the types.
    ///
    /// ```swift
    /// .saveFile(name: "Drawing").types([
    ///     FileType("PNG Image", extensions: ["png"]),
    ///     FileType("PDF Document", extensions: ["pdf"]),
    /// ])
    /// ```
    ///
    /// On macOS, this sets ``AppKitFileDialogConfiguration/allowedContentTypes``, and
    /// ``AppKitFileDialogConfiguration/showsContentTypes`` if there are several types. A dialog that opens files
    /// accepts all the types at once, without listing them. A dialog that saves a file gives it the extension that the
    /// system prefers for the type, such as `jpeg` for `jpg`.
    ///
    /// On Windows, this sets ``Win32FileDialogConfiguration/fileTypes``. The dialog lists the types, for the user to
    /// choose one. If there are several, a dialog that opens files also lists them all as one, which comes first. On
    /// Linux, this sets ``GTK4FileDialogConfiguration/filters``, which the dialog lists in the same way.
    ///
    /// - Parameter types: The types of file, or an empty array for any type.
    /// - Returns: The changed dialog.
    public func types(_ types: [FileType]) -> FileDialog {
        appKit {
            $0.allowedContentTypes = types
            $0.showsContentTypes = types.count > 1
        }.win32 { $0.fileTypes = types }.gtk { $0.filters = types }
    }

    /// Returns a copy with the settings used on macOS changed by the given closure.
    ///
    /// Use this modifier for settings that only macOS has:
    ///
    /// ```swift
    /// let dialog = FileDialog.openFile.appKit { $0.treatsFilePackagesAsDirectories = true }
    /// ```
    ///
    /// - Parameter change: A closure that changes the settings it receives.
    /// - Returns: The changed dialog.
    public func appKit(_ change: (inout AppKitFileDialogConfiguration) -> Void) -> FileDialog {
        var dialog = self
        change(&dialog.appKit)
        return dialog
    }

    /// Returns a copy with the settings used on Windows changed by the given closure.
    ///
    /// - Parameter change: A closure that changes the settings it receives.
    /// - Returns: The changed dialog.
    public func win32(_ change: (inout Win32FileDialogConfiguration) -> Void) -> FileDialog {
        var dialog = self
        change(&dialog.win32)
        return dialog
    }

    /// Returns a copy with the settings used on Linux changed by the given closure.
    ///
    /// - Parameter change: A closure that changes the settings it receives.
    /// - Returns: The changed dialog.
    public func gtk(_ change: (inout GTK4FileDialogConfiguration) -> Void) -> FileDialog {
        var dialog = self
        change(&dialog.gtk)
        return dialog
    }
}

// MARK: - Presets that answer one URL

public extension FileDialog where Answer == URL? {
    /// A dialog that opens a file. Its answer is the file's URL, or `nil` if the user cancels.
    static var openFile: FileDialog {
        .init(.openFile) { $0.first }
    }

    /// A dialog that opens a directory. Its answer is the directory's URL, or `nil` if the user cancels.
    static var openDirectory: FileDialog {
        FileDialog(.openDirectory) { $0.first }.choosingDirectories()
    }

    /// A dialog that chooses where to save a file. Its answer is the file's URL, or `nil` if the user cancels.
    ///
    /// The dialog doesn't create the file. If a file with that name exists, the system asks the user whether to replace
    /// it, so the URL can be written to without asking again.
    ///
    /// ```swift
    /// @Invocable func save() {
    ///     Task {
    ///         if let url = await present(.saveFile(name: "Notes.txt")) {
    ///             try? Data(text.utf8).write(to: url)
    ///         }
    ///     }
    /// }
    /// ```
    ///
    /// On macOS, the name is ``AppKitFileDialogConfiguration/nameFieldStringValue``; on Windows,
    /// ``Win32FileDialogConfiguration/fileName``; on Linux, ``GTK4FileDialogConfiguration/initialName``.
    ///
    /// - Parameter name: The name suggested to the user, or empty for the system's own.
    /// - Returns: The dialog.
    static func saveFile(name: String = "") -> FileDialog {
        FileDialog(.saveFile) { $0.first }.appKit {
            $0.nameFieldStringValue = name
            $0.canCreateDirectories = true
        }.win32 { $0.fileName = name }.gtk { $0.initialName = name }
    }
}

// MARK: - Presets that answer several URLs

public extension FileDialog where Answer == [URL] {
    /// A dialog that opens one or more files. Its answer is their URLs, or an empty array if the user cancels.
    static var openFiles: FileDialog {
        .init(.openFiles) { $0 }
    }

    /// A dialog that opens one or more directories. Its answer is their URLs, or an empty array if the user cancels.
    static var openDirectories: FileDialog {
        FileDialog(.openDirectories) { $0 }.choosingDirectories()
    }
}

private extension FileDialog {
    /// Returns a copy that chooses directories instead of files.
    func choosingDirectories() -> FileDialog {
        appKit {
            $0.canChooseFiles = false
            $0.canChooseDirectories = true
            $0.canCreateDirectories = true
        }
    }
}

// MARK: - FileDialogKind

/// What the user chooses in a ``FileDialog``.
enum FileDialogKind {
    /// A file to open.
    case openFile
    /// Files to open.
    case openFiles
    /// A directory to open.
    case openDirectory
    /// Directories to open.
    case openDirectories
    /// Where to save a file.
    case saveFile

    /// Whether the user chooses directories instead of files.
    var choosesDirectories: Bool {
        switch self {
        case .openDirectory, .openDirectories: true
        case .openFile, .openFiles, .saveFile: false
        }
    }

    /// Whether the user can choose more than one file or directory.
    var allowsMultipleSelection: Bool {
        switch self {
        case .openFiles, .openDirectories: true
        case .openFile, .openDirectory, .saveFile: false
        }
    }
}

// MARK: - FileDialogRequest

/// A ``FileDialog`` as each port receives it, without the type of its answer.
struct FileDialogRequest {
    /// What the user chooses.
    let kind: FileDialogKind
    /// The settings used on macOS.
    let appKit: AppKitFileDialogConfiguration
    /// The settings used on Windows.
    let win32: Win32FileDialogConfiguration
    /// The settings used on Linux.
    let gtk: GTK4FileDialogConfiguration
}
