import Foundation

// MARK: - NativeFileDialog

/// A ``FileDialog`` on Linux: GTK's `GtkFileDialog`, shown over a window or on its own.
///
/// The dialog is a ``GTKFileDialog``, on GTK's thread, which answers asynchronously, so the main actor goes on
/// meanwhile.
@MainActor
final class NativeFileDialog: PlatformFileDialog {
    /// GTK's dialog, on GTK's thread.
    private let dialog: GTKFileDialog
    /// What to call when the dialog ends; `nil` before it's shown and after it ended.
    private var completion: (@MainActor ([URL]) -> Void)?

    /// Creates the dialog of `request`, with its Linux settings, without showing it.
    init(_ request: FileDialogRequest) {
        let options = Self.options(of: request)
        dialog = GTKThread.sync {
            GTKFileDialog(options)
        }
    }

    // MARK: Settings

    /// What the dialog of a request is like.
    static func options(of request: FileDialogRequest) -> GTKFileDialog.Options {
        let settings = request.gtk
        var options = GTKFileDialog.Options()
        options.kind = switch request.kind {
        case .openFile: .openFile
        case .openFiles: .openFiles
        case .saveFile: .saveFile
        case .openDirectory: .selectFolder
        case .openDirectories: .selectFolders
        }
        options.title = settings.title
        options.acceptLabel = settings.acceptLabel
        options.isModal = settings.isModal
        if let folder = settings.initialFolder {
            if folder.isFileURL {
                options.initialFolder = folder.path(percentEncoded: false)
            }
            else {
                programmingError("a file dialog needs a file URL for its directory, but received \(folder)")
            }
        }
        if request.kind == .saveFile, !settings.initialName.isEmpty {
            options.initialName = settings.initialName
        }
        options.filters = filters(of: request)
        return options
    }

    /// The types that the dialog lists: their names, and the extensions of their files.
    ///
    /// A dialog that opens files starts with all the types at once, if there are several.
    private static func filters(of request: FileDialogRequest) -> [GTKFileDialog.Filter] {
        guard !request.kind.choosesDirectories else {
            return []
        }
        let types = request.gtk.filters.filter { !$0.extensions.isEmpty }
        var filters = types.map { GTKFileDialog.Filter(name: $0.name, extensions: $0.extensions) }
        if request.kind != .saveFile, types.count > 1 {
            let names = types.map(\.name).joined(separator: ", ")
            filters.insert(GTKFileDialog.Filter(name: names, extensions: types.flatMap(\.extensions)), at: 0)
        }
        return filters
    }

    // MARK: Showing

    /// Shows the dialog over `window`, if it's on the screen, or on its own.
    func run(on window: NativeWindow?, completion: @escaping @MainActor ([URL]) -> Void) {
        self.completion = completion
        let dialog = dialog
        let parent = window.flatMap { $0.isShown ? $0.window : nil }
        GTKThread.post { [weak self] in
            dialog.show(over: parent) { result in
                Task { @MainActor in
                    self?.finished(with: result)
                }
            }
        }
    }

    /// Passes on what the dialog answered.
    private func finished(with result: Result<[URL], DialogFailure>) {
        switch result {
        case let .success(urls):
            end(with: urls)
        case let .failure(failure):
            SDLogger.swiftDuet.warning("A file dialog could not be shown: \(failure)")
            end(with: [])
        }
    }

    /// Dismisses the dialog, as if the user had cancelled it.
    func cancel() {
        guard completion != nil else {
            return
        }
        end(with: [])
        let dialog = dialog
        GTKThread.post {
            dialog.cancel()
        }
    }

    /// Passes on the answer, the first time it's called.
    private func end(with urls: [URL]) {
        let completion = completion
        self.completion = nil
        completion?(urls)
    }
}
