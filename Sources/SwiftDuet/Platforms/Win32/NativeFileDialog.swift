import Foundation
import WindowsLayerBindings

// MARK: - NativeFileDialog

/// A ``FileDialog`` on Windows, shown over a window or on its own.
///
/// It's open on the windows' thread, so the main actor goes on meanwhile. If several dialogs are shown at once, over
/// different windows, the answers of the first ones wait for the last one to close.
@MainActor
final class NativeFileDialog: PlatformFileDialog {
    /// The system's dialog, or `nil` if it couldn't be created.
    private let dialog: Win32FileDialog?
    /// What to call when the dialog ends; `nil` before it's shown and after it ended.
    private var completion: (@MainActor ([URL]) -> Void)?

    /// Creates the dialog of `request`, with its Windows settings, without showing it.
    init(_ request: FileDialogRequest) {
        do {
            dialog = try Win32FileDialog(Self.options(of: request))
        }
        catch {
            SDLogger.swiftDuet.warning("A file dialog could not be created: \(error)")
            dialog = nil
        }
    }

    // MARK: Settings

    /// What the dialog of a request is like.
    static func options(of request: FileDialogRequest) -> Win32FileDialog.Options {
        let settings = request.win32
        var options = Win32FileDialog.Options()
        options.isSaving = request.kind == .saveFile
        options.choosesDirectories = request.kind.choosesDirectories
        options.allowsMultipleSelection = request.kind.allowsMultipleSelection
        options.showsHidden = settings.forcesShowHidden
        options.followsLinks = settings.dereferencesLinks
        options.addsToRecent = settings.addsToRecent
        options.isStrictAboutFileTypes = settings.isStrictAboutFileTypes
        options.title = settings.title
        options.buttonLabel = settings.okButtonLabel
        options.identifier = settings.clientGUID
        if let folder = settings.folder {
            if folder.isFileURL {
                options.folder = folder.windowsPath
            }
            else {
                programmingError("a file dialog needs a file URL for its directory, but received \(folder)")
            }
        }
        options.fileTypes = fileTypes(of: request)
        if options.isSaving {
            options.fileName = settings.fileName.isEmpty ? nil : settings.fileName
            options.fileNameLabel = settings.fileNameLabel
            options.defaultExtension = settings.fileTypes.first?.extensions.first
        }
        return options
    }

    /// The types that the dialog lists: their names, and the patterns of the names of their files.
    ///
    /// A dialog that opens files starts with all the types at once, if there are several.
    private static func fileTypes(of request: FileDialogRequest) -> [Win32FileDialog.FileType] {
        let types = request.win32.fileTypes.filter { !$0.extensions.isEmpty }
        guard !request.kind.choosesDirectories else {
            return []
        }
        /// A type of the files with any of the extensions.
        func type(_ name: String, _ extensions: [String]) -> Win32FileDialog.FileType {
            .init(name: name, pattern: extensions.map { "*." + $0 }.joined(separator: ";"))
        }
        var listed = types.map { type($0.name, $0.extensions) }
        if request.kind != .saveFile, types.count > 1 {
            let names = types.map(\.name).joined(separator: ", ")
            listed.insert(type(names, types.flatMap(\.extensions)), at: 0)
        }
        return listed
    }

    // MARK: Showing

    /// Shows the dialog over `window`, if it's on the screen, or on its own.
    func run(on window: NativeWindow?, completion: @escaping @MainActor ([URL]) -> Void) {
        self.completion = completion
        guard let dialog else {
            end(with: [])
            return
        }
        let owner = window.flatMap { $0.isShown ? $0.window : nil }
        dialog.show(over: owner) { [self] result in
            switch result {
            case let .success(paths):
                end(with: paths.map { URL(fileURLWithPath: $0) })
            case let .failure(error):
                SDLogger.swiftDuet.warning("A file dialog could not be shown: \(error)")
                end(with: [])
            }
        }
    }

    /// Dismisses the dialog, as if the user had cancelled it.
    func cancel() {
        guard completion != nil else {
            return
        }
        end(with: [])
        dialog?.cancel()
    }

    /// Passes on the answer, the first time it's called.
    private func end(with urls: [URL]) {
        let completion = completion
        self.completion = nil
        completion?(urls)
    }
}
