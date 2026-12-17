import Foundation

// MARK: - NativeFileDialog

/// Linux ``FileDialog`` backed by GTK's `GtkFileDialog`, presented either modally over a window or standalone.
///
/// The underlying ``GTKFileDialog`` runs on the GTK thread and reports its result asynchronously without blocking the
/// main actor.
@MainActor
final class NativeFileDialog: PlatformFileDialog {
    /// Underlying GTK file dialog managed on the GTK thread.
    private let dialog: GTKFileDialog
    /// Completion callback invoked when the dialog closes; `nil` before presentation and after dismissal.
    private var completion: (@MainActor ([URL]) -> Void)?

    /// Creates a file dialog configured for `request` without presenting it yet.
    init(_ request: FileDialogRequest) {
        let options = Self.options(of: request)
        dialog = GTKThread.sync {
            GTKFileDialog(options)
        }
    }

    // MARK: Settings

    /// Converts a platform-neutral request into GTK file dialog options.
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

    /// Builds GTK file type filters from `request`, prepending a combined filter when opening multiple file types.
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

    /// Presents the dialog over `window` (if currently on screen) or standalone.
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

    /// Delivers the dialog result, logging a warning and returning an empty array on failure.
    private func finished(with result: Result<[URL], DialogFailure>) {
        switch result {
        case let .success(urls):
            end(with: urls)
        case let .failure(failure):
            SDLogger.swiftDuet.warning("A file dialog could not be shown: \(failure)")
            end(with: [])
        }
    }

    /// Cancels the active dialog programmatically and completes with an empty result.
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

    /// Invokes the completion callback on first call and clears it afterwards.
    private func end(with urls: [URL]) {
        let completion = completion
        self.completion = nil
        completion?(urls)
    }
}
