import Foundation
import WindowsLayer

// MARK: - Win32FileDialog

/// A system dialog in which the user chooses files or directories.
@MainActor
public final class Win32FileDialog {
    /// A type of file that a dialog lists.
    public struct FileType: Sendable, Equatable {
        /// What it's called.
        public let name: String
        /// The patterns of its files' names, separated by semicolons, such as `*.png;*.jpg`.
        public let pattern: String

        /// Creates a type of file.
        ///
        /// - Parameters:
        ///   - name: What it's called.
        ///   - pattern: The patterns of its files' names, separated by semicolons.
        public init(name: String, pattern: String) {
            self.name = name
            self.pattern = pattern
        }
    }

    /// What a dialog is like.
    public struct Options: Sendable, Equatable {
        /// Whether the user chooses where to save a file.
        public var isSaving = false
        /// Whether the user chooses directories.
        public var choosesDirectories = false
        /// Whether the user can choose several.
        public var allowsMultipleSelection = false
        /// Whether hidden files are shown.
        public var showsHidden = false
        /// Whether choosing a shortcut chooses what it's to.
        public var followsLinks = true
        /// Whether what the user chooses goes to the recent documents.
        public var addsToRecent = true
        /// Whether a file that is saved must have one of the extensions listed.
        public var isStrictAboutFileTypes = false
        /// The title, or `nil` for the system's.
        public var title: String?
        /// The text of the button that accepts, or `nil` for the system's.
        public var buttonLabel: String?
        /// The path of the directory where it starts, or `nil` for the system's choice.
        public var folder: String?
        /// The name of the file to save, or `nil` for none.
        public var fileName: String?
        /// The text beside the file's name, or `nil` for the system's.
        public var fileNameLabel: String?
        /// The extension of the names without one, or `nil` for none.
        public var defaultExtension: String?
        /// The identifier with which the system remembers the dialog, or `nil` for none.
        public var identifier: UUID?
        /// The types of file that it lists.
        public var fileTypes: [FileType] = []

        /// Creates the options of a dialog that opens a file.
        public init() {
        }
    }

    /// The layer's dialog.
    private let pointer: OpaquePointer

    /// Creates a dialog, without showing it.
    ///
    /// - Parameter options: What the dialog is like.
    /// - Throws: The system's error, if the dialog can't be created.
    public init(_ options: Options) throws(WindowsError) {
        var dialog: OpaquePointer?
        let texts = Texts()
        let types = options.fileTypes.map { WLFileType(name: texts.add($0.name), pattern: texts.add($0.pattern)) }
        let identifier = options.identifier.map { identifier in
            withUnsafeBytes(of: identifier.uuid) { Array($0) }
        }
        let result = withExtendedLifetime(texts) {
            types.withUnsafeBufferPointer { types in
                /// Creates the dialog, given the bytes of its identifier.
                func create(identifier: UnsafePointer<UInt8>?) -> WLResult {
                    var native = WLFileDialogOptions(
                        isSaving: options.isSaving,
                        choosesDirectories: options.choosesDirectories,
                        allowsMultipleSelection: options.allowsMultipleSelection,
                        showsHidden: options.showsHidden,
                        followsLinks: options.followsLinks,
                        addsToRecent: options.addsToRecent,
                        isStrictAboutFileTypes: options.isStrictAboutFileTypes,
                        title: texts.add(options.title),
                        buttonLabel: texts.add(options.buttonLabel),
                        folder: texts.add(options.folder),
                        fileName: texts.add(options.fileName),
                        fileNameLabel: texts.add(options.fileNameLabel),
                        defaultExtension: texts.add(options.defaultExtension),
                        identifier: identifier,
                        fileTypes: types.baseAddress,
                        fileTypeCount: types.count
                    )
                    return WLFileDialogCreate(&native, &dialog)
                }
                guard let identifier else {
                    return create(identifier: nil)
                }
                return identifier.withUnsafeBufferPointer { create(identifier: $0.baseAddress) }
            }
        }
        try WindowsError.check(result)
        guard let dialog else {
            throw WindowsError(result: result)
        }
        pointer = dialog
    }

    isolated deinit {
        WLFileDialogRelease(pointer)
    }

    /// Shows the dialog, and returns at once.
    ///
    /// - Parameters:
    ///   - owner: The window over which it's shown, or `nil` to show it on its own.
    ///   - completion: The function that receives the paths that the user chose; none if the dialog was dismissed, or
    /// the system's error. It's always called, once.
    public func show(
        over owner: Win32Window?,
        completion: @escaping @MainActor @Sendable (Result<[String], WindowsError>) -> Void
    ) {
        let context = Unmanaged.passRetained(Completion(completion)).toOpaque()
        WLFileDialogShow(pointer, owner?.pointer, finishFileDialog, context)
    }

    /// Dismisses the dialog, as if the user had. If it isn't shown yet, it won't be.
    public func cancel() {
        WLFileDialogCancel(pointer)
    }
}

/// Receives the answer of a dialog of the layer's.
private func finishFileDialog(
    _ context: UnsafeMutableRawPointer,
    _ result: WLResult,
    _ paths: UnsafePointer<UnsafePointer<UInt16>>,
    _ count: Int
) {
    let completion = Unmanaged<Completion<Result<[String], WindowsError>>>.fromOpaque(context).takeRetainedValue()
    let error = WindowsError(result: result)
    guard result >= 0 || error.isCancelled else {
        completion.finish(with: .failure(error))
        return
    }
    completion.finish(with: .success((0 ..< count).map { String(utf16: paths[$0]) }))
}

// MARK: - SystemShell

/// Messages to the user, and what's left to other applications.
public enum SystemShell {
    /// Shows a message about an error, and returns at once.
    ///
    /// - Parameters:
    ///   - message: The message.
    ///   - title: The title of its window.
    ///   - isQuestion: Whether it's a question, with a button for each answer, rather than one to dismiss it.
    ///   - completion: The function that receives whether the user answered yes. It's always called, once.
    public static func showError(
        _ message: String,
        title: String,
        isQuestion: Bool,
        completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        let context = Unmanaged.passRetained(Completion(completion)).toOpaque()
        let texts = Texts()
        withExtendedLifetime(texts) {
            WLShowError(texts.add(message), texts.add(title), isQuestion, finishMessage, context)
        }
    }

    /// Opens a URL in the system's browser or mail client.
    ///
    /// - Parameter url: The URL.
    public static func open(_ url: URL) {
        url.absoluteString.withUTF16Text { WLOpenURL($0) }
    }
}

/// Receives the answer to a message of the layer's.
private func finishMessage(_ context: UnsafeMutableRawPointer, _ isAccepted: Bool) {
    Unmanaged<Completion<Bool>>.fromOpaque(context).takeRetainedValue().finish(with: isAccepted)
}
