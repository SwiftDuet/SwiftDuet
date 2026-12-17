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
        let dialog = Int(bitPattern: dialog)
        let cancellable = Int(bitPattern: cancellable)
        GTKThread.post {
            if let pointer = UnsafeMutableRawPointer(bitPattern: dialog) {
                g_object_unref(pointer)
            }
            if let pointer = UnsafeMutableRawPointer(bitPattern: cancellable) {
                g_object_unref(pointer)
            }
        }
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
        case .openFile: gtk_file_dialog_open(dialog, parent, cancellable, handleFileDialog, data)
        case .openFiles: gtk_file_dialog_open_multiple(dialog, parent, cancellable, handleFileDialog, data)
        case .saveFile: gtk_file_dialog_save(dialog, parent, cancellable, handleFileDialog, data)
        case .selectFolder: gtk_file_dialog_select_folder(dialog, parent, cancellable, handleFileDialog, data)
        case .selectFolders:
            gtk_file_dialog_select_multiple_folders(dialog, parent, cancellable, handleFileDialog, data)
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
        guard let error else {
            return .success(urls)
        }
        let isDialogError = error.pointee.domain == gtk_dialog_error_quark()
        let isFailure = !isDialogError || error.pointee.code == Int32(GTK_DIALOG_ERROR_FAILED.rawValue)
        let message = takeMessage(of: error) ?? "unknown error"
        return isFailure ? .failure(DialogFailure(message: message)) : .success([])
    }
}

/// Error reported when a `GtkFileDialog` fails.
struct DialogFailure: Error, CustomStringConvertible {
    let message: String

    var description: String {
        message
    }
}

/// Converts a `GFile` to a `URL` (preferring a local file path) and releases it.
private func takeURL(_ file: OpaquePointer) -> URL? {
    defer { g_object_unref(UnsafeMutableRawPointer(file)) }
    if let path = g_file_get_path(file) {
        defer { g_free(path) }
        return URL(fileURLWithPath: String(cString: path))
    }
    guard let uri = g_file_get_uri(file) else {
        return nil
    }
    defer { g_free(uri) }
    return URL(string: String(cString: uri))
}

/// Converts a `GListModel` of `GFile`s to `[URL]` and releases it.
private func takeURLs(_ files: OpaquePointer) -> [URL] {
    defer { g_object_unref(UnsafeMutableRawPointer(files)) }
    return (0 ..< g_list_model_get_n_items(files)).compactMap { index in
        g_list_model_get_item(files, index).flatMap { takeURL(OpaquePointer($0)) }
    }
}

/// `GAsyncReadyCallback` for `GtkFileDialog` operations.
private func handleFileDialog(_ source: UnsafeMutablePointer<GObject>?, _ result: OpaquePointer?, _ data: gpointer?) {
    CallbackBox<OpaquePointer?>.call(data, with: result)
}
