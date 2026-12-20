import CGTK
import Foundation

// MARK: - GTKFileDialog

/// GTK-thread wrapper around `GtkFileDialog`; created and used exclusively on ``GTKThread``.
///
/// Uses the desktop portal file chooser when available and delivers results asynchronously so ``GTKThread`` stays
/// responsive.
final class GTKFileDialog: @unchecked Sendable {
    /// Selection mode.
    enum Kind: Sendable {
        case openFile
        case openFiles
        case saveFile
        case selectFolder
        case selectFolders
    }

    /// File extension filter displayed in the dialog.
    struct Filter: Sendable, Equatable {
        var name: String
        var extensions: [String]
    }

    /// Configuration options for creating a `GtkFileDialog`.
    struct Options: Sendable, Equatable {
        var kind = Kind.openFile
        var title: String?
        var acceptLabel: String?
        /// Initial directory path, or `nil` for the system default.
        var initialFolder: String?
        var initialName: String?
        var filters: [Filter] = []
        var isModal = true
    }

    /// Underlying `GtkFileDialog` pointer.
    private let dialog: OpaquePointer
    /// `GCancellable` used to dismiss the dialog programmatically.
    private let cancellable: UnsafeMutablePointer<GCancellable>
    /// Selection mode.
    private let kind: Kind

    /// Creates a hidden `GtkFileDialog` on ``GTKThread``.
    init(_ options: Options) {
        precondition(GTKThread.isCurrent, "SwiftDuet: a file dialog must be created on GTK's thread")
        guard let dialog = gtk_file_dialog_new(), let cancellable = g_cancellable_new() else {
            preconditionFailure("SwiftDuet: could not create a file dialog")
        }
        self.dialog = dialog
        self.cancellable = cancellable
        kind = options.kind
        if let title = options.title {
            gtk_file_dialog_set_title(dialog, title)
        }
        if let label = options.acceptLabel {
            gtk_file_dialog_set_accept_label(dialog, label)
        }
        if let path = options.initialFolder, let folder = g_file_new_for_path(path) {
            gtk_file_dialog_set_initial_folder(dialog, folder)
            g_object_unref(UnsafeMutableRawPointer(folder))
        }
        if let name = options.initialName {
            gtk_file_dialog_set_initial_name(dialog, name)
        }
        gtk_file_dialog_set_modal(dialog, options.isModal ? 1 : 0)
        setFilters(options.filters)
    }

    /// Releases `dialog` and `cancellable` on ``GTKThread``.
    deinit {
        releaseOnGTKThread(UnsafeMutableRawPointer(dialog), cancellable)
    }

    /// Populates the dialog's file filters, selecting the first as the default.
    private func setFilters(_ filters: [Filter]) {
        guard !filters.isEmpty, let store = g_list_store_new(gtk_file_filter_get_type()) else {
            return
        }
        for item in filters {
            guard let filter = gtk_file_filter_new() else {
                continue
            }
            gtk_file_filter_set_name(filter, item.name)
            for fileExtension in item.extensions {
                gtk_file_filter_add_suffix(filter, fileExtension)
            }
            g_list_store_append(store, UnsafeMutableRawPointer(filter))
            if item == filters.first {
                gtk_file_dialog_set_default_filter(dialog, filter)
            }
            g_object_unref(UnsafeMutableRawPointer(filter))
        }
        gtk_file_dialog_set_filters(dialog, store)
        g_object_unref(UnsafeMutableRawPointer(store))
    }

    /// Displays the dialog (transient for `window` if non-`nil`) and calls `completion` with the selected URLs, an
    /// empty array if cancelled, or a failure.
    func show(over window: GTKWindow?, completion: @escaping @Sendable (Result<[URL], DialogFailure>) -> Void) {
        let kind = kind
        let dialog = dialog
        let box = CallbackBox<OpaquePointer?> { result in
            completion(Self.finish(kind, of: dialog, result: result))
        }
        let parent = window?.window
        let data = box.retainedData()
        switch kind {
        case .openFile: gtk_file_dialog_open(dialog, parent, cancellable, handleAsyncResult, data)
        case .openFiles: gtk_file_dialog_open_multiple(dialog, parent, cancellable, handleAsyncResult, data)
        case .saveFile: gtk_file_dialog_save(dialog, parent, cancellable, handleAsyncResult, data)
        case .selectFolder: gtk_file_dialog_select_folder(dialog, parent, cancellable, handleAsyncResult, data)
        case .selectFolders:
            gtk_file_dialog_select_multiple_folders(dialog, parent, cancellable, handleAsyncResult, data)
        }
    }

    /// Cancels the dialog as if the user dismissed it.
    func cancel() {
        g_cancellable_cancel(cancellable)
    }

    /// Extracts selected URLs (or cancellation / failure) from a completed `GAsyncResult`.
    private static func finish(
        _ kind: Kind,
        of dialog: OpaquePointer,
        result: OpaquePointer?
    ) -> Result<[URL], DialogFailure> {
        var error: UnsafeMutablePointer<GError>?
        let urls: [URL]
        switch kind {
        case .openFile, .saveFile, .selectFolder:
            let file = switch kind {
            case .openFile: gtk_file_dialog_open_finish(dialog, result, &error)
            case .saveFile: gtk_file_dialog_save_finish(dialog, result, &error)
            default: gtk_file_dialog_select_folder_finish(dialog, result, &error)
            }
            urls = file.flatMap(takeURL).map { [$0] } ?? []
        case .openFiles, .selectFolders:
            let files = kind == .openFiles
                ? gtk_file_dialog_open_multiple_finish(dialog, result, &error)
                : gtk_file_dialog_select_multiple_folders_finish(dialog, result, &error)
            urls = files.map(takeURLs) ?? []
        }
        // A dismissed dialog has an error too, and no files.
        return DialogFailure(error).map(Result.failure) ?? .success(urls)
    }
}

/// Error reported when a GTK dialog fails.
struct DialogFailure: Error, CustomStringConvertible {
    let message: String

    /// Reads and frees the error that a GTK dialog's operation ended with, returning `nil` if there's none, or if it
    /// only says that the dialog was cancelled or dismissed.
    init?(_ error: UnsafeMutablePointer<GError>?) {
        guard let error else {
            return nil
        }
        let isDismissal = error.pointee.domain == gtk_dialog_error_quark()
            && error.pointee.code != Int32(GTK_DIALOG_ERROR_FAILED.rawValue)
        guard let message = takeMessage(of: error), !isDismissal else {
            return nil
        }
        self.message = message
    }

    var description: String {
        message
    }
}

/// Converts a `GFile` to a `URL` (preferring a local file path) and releases it.
private func takeURL(_ file: OpaquePointer) -> URL? {
    defer { g_object_unref(UnsafeMutableRawPointer(file)) }
    return url(ofFile: file)
}

/// Converts a `GListModel` of `GFile`s to `[URL]` and releases it.
private func takeURLs(_ files: OpaquePointer) -> [URL] {
    defer { g_object_unref(UnsafeMutableRawPointer(files)) }
    return (0 ..< g_list_model_get_n_items(files)).compactMap { index in
        g_list_model_get_item(files, index).flatMap { takeURL(OpaquePointer($0)) }
    }
}
