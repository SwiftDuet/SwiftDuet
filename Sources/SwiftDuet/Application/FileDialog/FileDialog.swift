import Foundation

// MARK: - FileDialog

/// Cross-platform system file and directory chooser dialog configuration.
///
/// Start from a preset (which determines selection cardinality and return type), chain cross-platform modifiers, and
/// pass to ``Window/present(_:)-(FileDialog<Answer>)``:
///
/// ```swift
/// @Invocable func openImage() {
///     Task {
///         let images = FileType("Images", extensions: ["png", "jpg", "jpeg"])
///         guard let url = await present(.openFile.types([images])) else {
///             return    // user cancelled
///         }
///         image = try? Data(contentsOf: url)
///     }
/// }
/// ```
///
/// | Preset | Return type | On cancellation |
/// |---|---|---|
/// | ``openFile`` | `URL?` | `nil` |
/// | ``openFiles`` | `[URL]` | `[]` |
/// | ``openDirectory`` | `URL?` | `nil` |
/// | ``openDirectories`` | `[URL]` | `[]` |
/// | ``saveFile(name:)`` | `URL?` | `nil` |
///
/// The dialog only picks URLs (it does not read or write files). Dialogs are initiated exclusively from Swift; expose
/// an `@Invocable` method when the frontend needs to trigger one.
///
/// Stores separate per-platform settings (``appKit``, ``win32``, ``gtk``); cross-platform modifiers update all
/// applicable platforms, and platform-specific closures adjust individual platforms:
///
/// ```swift
/// let dialog = FileDialog.openDirectory.title("Project").appKit { $0.showsHiddenFiles = true }
/// ```
///
/// - Note: On macOS, sandboxed apps require `com.apple.security.files.user-selected.read-write` (or `.read-only` if
/// only opening files).
public struct FileDialog<Answer: Sendable>: Sendable {
    /// macOS-specific configuration.
    public var appKit: AppKitFileDialogConfiguration

    /// Windows-specific configuration.
    public var win32: Win32FileDialogConfiguration

    /// Linux/GTK-specific configuration.
    public var gtk: GTK4FileDialogConfiguration

    /// Dialog mode (open file/files/directory/directories or save file).
    private let kind: FileDialogKind

    /// Maps selected URLs (or `[]` when cancelled) into the typed return value.
    let answer: @Sendable ([URL]) -> Answer

    /// Type-erased request passed to the platform presenter.
    var request: FileDialogRequest {
        .init(kind: kind, appKit: appKit, win32: win32, gtk: gtk)
    }

    /// Creates a dialog of `kind` with default platform configurations.
    fileprivate init(_ kind: FileDialogKind, answer: @escaping @Sendable ([URL]) -> Answer) {
        self.kind = kind
        self.answer = answer
        appKit = AppKitFileDialogConfiguration()
        win32 = Win32FileDialogConfiguration()
        gtk = GTK4FileDialogConfiguration()
    }

    // MARK: Modifiers

    /// Returns a copy displaying `title` to describe what the user should choose.
    ///
    /// Sets ``AppKitFileDialogConfiguration/message`` on macOS (as panels hide titles),
    /// ``Win32FileDialogConfiguration/title`` on Windows, and ``GTK4FileDialogConfiguration/title`` on Linux.
    ///
    /// - Parameter title: Title/message text, or `nil` for the system default.
    /// - Returns: Updated dialog copy.
    public func title(_ title: String?) -> FileDialog {
        appKit { $0.message = title }.win32 { $0.title = title }.gtk { $0.title = title }
    }

    /// Returns a copy overriding the confirmation button label (such as Open or Save).
    ///
    /// Sets ``AppKitFileDialogConfiguration/prompt`` on macOS, ``Win32FileDialogConfiguration/okButtonLabel`` on
    /// Windows, and ``GTK4FileDialogConfiguration/acceptLabel`` on Linux.
    ///
    /// - Parameter label: Button text, or `nil` for the system default.
    /// - Returns: Updated dialog copy.
    public func buttonLabel(_ label: String?) -> FileDialog {
        appKit { $0.prompt = label }.win32 { $0.okButtonLabel = label }.gtk { $0.acceptLabel = label }
    }

    /// Returns a copy that shows the given directory first.
    ///
    /// The user can go to any other directory. On macOS, this sets ``AppKitFileDialogConfiguration/directoryURL``; on
    /// Windows, ``Win32FileDialogConfiguration/folder``; on Linux, ``GTK4FileDialogConfiguration/initialFolder``.
    ///
    /// - Parameter url: Initial directory file URL, or `nil` for the system's remembered folder (non-file URLs trigger
    /// a programming error when shown).
    /// - Returns: Updated dialog copy.
    public func directory(_ url: URL?) -> FileDialog {
        appKit { $0.directoryURL = url }.win32 { $0.folder = url }.gtk { $0.initialFolder = url }
    }

    /// Returns a copy restricting selectable or saveable files to `types`.
    ///
    /// Open dialogs filter displayed files to these types; save dialogs default to the first type's extension unless
    /// overridden. Directory dialogs ignore filters.
    ///
    /// ```swift
    /// .saveFile(name: "Drawing").types([
    ///     FileType("PNG Image", extensions: ["png"]),
    ///     FileType("PDF Document", extensions: ["pdf"]),
    /// ])
    /// ```
    ///
    /// - **macOS**: Sets ``AppKitFileDialogConfiguration/allowedContentTypes`` (and enables
    ///   ``AppKitFileDialogConfiguration/showsContentTypes`` when multiple types are provided; save dialogs use the
    ///   system's preferred extension such as `.jpeg` for `jpg`).
    /// - **Windows**: Sets ``Win32FileDialogConfiguration/fileTypes`` with a format dropdown (prepending a combined
    /// filter for multi-type open dialogs).
    /// - **Linux**: Sets ``GTK4FileDialogConfiguration/filters`` using the same filter dropdown behaviour.
    ///
    /// - Parameter types: Allowed file types, or `[]` to allow any file type.
    /// - Returns: Updated dialog copy.
    public func types(_ types: [FileType]) -> FileDialog {
        appKit {
            $0.allowedContentTypes = types
            $0.showsContentTypes = types.count > 1
        }.win32 { $0.fileTypes = types }.gtk { $0.filters = types }
    }

    /// Returns a copy with macOS-specific settings modified by `change`.
    ///
    /// ```swift
    /// let dialog = FileDialog.openFile.appKit { $0.treatsFilePackagesAsDirectories = true }
    /// ```
    ///
    /// - Parameter change: Closure mutating the macOS configuration.
    /// - Returns: Updated dialog copy.
    public func appKit(_ change: (inout AppKitFileDialogConfiguration) -> Void) -> FileDialog {
        var dialog = self
        change(&dialog.appKit)
        return dialog
    }

    /// Returns a copy with Windows-specific settings modified by `change`.
    ///
    /// - Parameter change: Closure mutating the Windows configuration.
    /// - Returns: Updated dialog copy.
    public func win32(_ change: (inout Win32FileDialogConfiguration) -> Void) -> FileDialog {
        var dialog = self
        change(&dialog.win32)
        return dialog
    }

    /// Returns a copy with Linux/GTK-specific settings modified by `change`.
    ///
    /// - Parameter change: Closure mutating the Linux/GTK configuration.
    /// - Returns: Updated dialog copy.
    public func gtk(_ change: (inout GTK4FileDialogConfiguration) -> Void) -> FileDialog {
        var dialog = self
        change(&dialog.gtk)
        return dialog
    }
}

// MARK: - Presets that answer one URL

public extension FileDialog where Answer == URL? {
    /// File chooser selecting a single file (returns `nil` if cancelled).
    static var openFile: FileDialog {
        .init(.openFile) { $0.first }
    }

    /// Directory chooser selecting a single folder (returns `nil` if cancelled).
    static var openDirectory: FileDialog {
        FileDialog(.openDirectory) { $0.first }.choosingDirectories()
    }

    /// Save file chooser selecting a destination URL (returns `nil` if cancelled).
    ///
    /// Prompts before overwriting existing files and does not create the file itself, so you can write directly to the
    /// returned URL.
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
    /// Sets ``AppKitFileDialogConfiguration/nameFieldStringValue`` on macOS,
    /// ``Win32FileDialogConfiguration/fileName`` on Windows, and ``GTK4FileDialogConfiguration/initialName`` on Linux.
    ///
    /// - Parameter name: Suggested default filename, or empty for the system default.
    /// - Returns: Configured save dialog.
    static func saveFile(name: String = "") -> FileDialog {
        FileDialog(.saveFile) { $0.first }.appKit {
            $0.nameFieldStringValue = name
            $0.canCreateDirectories = true
        }.win32 { $0.fileName = name }.gtk { $0.initialName = name }
    }
}

// MARK: - Presets that answer several URLs

public extension FileDialog where Answer == [URL] {
    /// File chooser selecting one or more files (returns `[]` if cancelled).
    static var openFiles: FileDialog {
        .init(.openFiles) { $0 }
    }

    /// Directory chooser selecting one or more folders (returns `[]` if cancelled).
    static var openDirectories: FileDialog {
        FileDialog(.openDirectories) { $0 }.choosingDirectories()
    }
}

private extension FileDialog {
    /// Returns a copy configured to select directories instead of files.
    func choosingDirectories() -> FileDialog {
        appKit {
            $0.canChooseFiles = false
            $0.canChooseDirectories = true
            $0.canCreateDirectories = true
        }
    }
}

// MARK: - FileDialogKind

/// File dialog selection mode.
enum FileDialogKind {
    /// Select a single file to open.
    case openFile
    /// Select one or more files to open.
    case openFiles
    /// Select a single directory.
    case openDirectory
    /// Select one or more directories.
    case openDirectories
    /// Choose a destination path to save a file.
    case saveFile

    /// Whether the dialog selects directories rather than files.
    var choosesDirectories: Bool {
        switch self {
        case .openDirectory, .openDirectories: true
        case .openFile, .openFiles, .saveFile: false
        }
    }

    /// Whether multiple selection is enabled.
    var allowsMultipleSelection: Bool {
        switch self {
        case .openFiles, .openDirectories: true
        case .openFile, .openDirectory, .saveFile: false
        }
    }
}

// MARK: - FileDialogRequest

/// Type-erased ``FileDialog`` payload passed to platform dialog backends.
struct FileDialogRequest {
    /// Selection mode.
    let kind: FileDialogKind
    /// macOS settings.
    let appKit: AppKitFileDialogConfiguration
    /// Windows settings.
    let win32: Win32FileDialogConfiguration
    /// Linux/GTK settings.
    let gtk: GTK4FileDialogConfiguration

    /// Returns `directory`, where the dialog starts, if it's a file URL. Logs a programming error and returns `nil` if
    /// it's any other URL.
    static func startingDirectory(_ directory: URL?) -> URL? {
        guard let directory else {
            return nil
        }
        guard directory.isFileURL else {
            programmingError("a file dialog needs a file URL for its directory, but received \(directory)")
            return nil
        }
        return directory
    }

    /// Returns the filters that a dialog of Windows or Linux lists for `types`: those with extensions, after one that
    /// combines them all if files are opened and there are several. A dialog that selects directories has none.
    func filters(for types: [FileType]) -> [FileType] {
        guard !kind.choosesDirectories else {
            return []
        }
        let types = types.filter { !$0.extensions.isEmpty }
        guard kind != .saveFile, types.count > 1 else {
            return types
        }
        let names = types.map(\.name).joined(separator: ", ")
        return [FileType(names, extensions: types.flatMap(\.extensions))] + types
    }
}
