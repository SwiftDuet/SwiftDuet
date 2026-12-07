import CGTK
import Foundation

// MARK: - GTKPrintDialog

/// GTK's print dialog, `GtkPrintDialog`, and the printing of a document with what the user chose, on ``GTKThread``,
/// where it's created and used only.
///
/// The dialog is the desktop's own, through its portal, where there is one, and answers asynchronously, so GTK's thread
/// goes on meanwhile. A page is printed by WebKit, with `WebKitPrintOperation`, and a PDF document by GTK, with
/// `gtk_print_dialog_print_file` after the dialog, or with a `GtkPrintJob` to the default printer without it.
final class GTKPrintDialog: @unchecked Sendable {
    /// How printing ended.
    enum Outcome: Sendable, Equatable {
        case printed
        case cancelled
        /// Printing failed, for the reason given.
        case failed(String)
    }

    /// What the dialog and the printing are like.
    struct Options: Sendable {
        /// The orientation that the dialog starts with, or `nil` for the system's own.
        var orientation: PrintOrientation?
        /// The text of the dialog's title bar, or `nil` for the system's own.
        var title: String?
        /// A file that the document is saved to as PDF, by GTK's printer that prints to files, instead of a printer and
        /// without the dialog. Tests set it.
        var savingURL: URL?
    }

    /// What the user chose in the dialog: the printer, its settings and the page's setup.
    final class Setup: @unchecked Sendable {
        /// GTK's setup, to which the object keeps a reference.
        fileprivate let setup: OpaquePointer

        /// Keeps a reference to GTK's setup.
        fileprivate init(_ setup: OpaquePointer) {
            self.setup = setup
        }

        /// Releases GTK's setup, on GTK's thread.
        deinit {
            let setup = Int(bitPattern: setup)
            GTKThread.post {
                if let setup = OpaquePointer(bitPattern: setup) {
                    gtk_print_setup_unref(setup)
                }
            }
        }
    }

    /// GTK's dialog.
    private let dialog: OpaquePointer
    /// Dismisses the dialog, and stops printing a PDF document after it.
    private let cancellable: UnsafeMutablePointer<GCancellable>
    /// What the dialog and the printing are like.
    private let options: Options
    /// Receives WebKit's signals about printing a page.
    private lazy var signals = SignalReceiver(self)
    /// The print operation of a page, while it prints.
    private var operation: OpaquePointer?
    /// Why printing the page failed, if it did.
    private var operationFailure: String?
    /// What to call when the page has printed.
    private var operationCompletion: (@Sendable (Outcome) -> Void)?

    /// Creates the dialog, on GTK's thread, without showing it.
    init(_ options: Options) {
        precondition(GTKThread.isCurrent, "SwiftDuet: a print dialog must be created on GTK's thread")
        guard let dialog = gtk_print_dialog_new(), let cancellable = g_cancellable_new() else {
            preconditionFailure("SwiftDuet: could not create a print dialog")
        }
        self.dialog = dialog
        self.cancellable = cancellable
        self.options = options
        if let title = options.title {
            gtk_print_dialog_set_title(dialog, title)
        }
        if let pageSetup = Self.pageSetup(options.orientation) {
            gtk_print_dialog_set_page_setup(dialog, pageSetup)
            g_object_unref(UnsafeMutableRawPointer(pageSetup))
        }
    }

    /// Releases GTK's objects, on GTK's thread.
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

    /// A page setup in an orientation, or `nil` for the system's own.
    private static func pageSetup(_ orientation: PrintOrientation?) -> OpaquePointer? {
        guard let orientation, let pageSetup = gtk_page_setup_new() else {
            return nil
        }
        gtk_page_setup_set_orientation(
            pageSetup,
            orientation == .landscape ? GTK_PAGE_ORIENTATION_LANDSCAPE : GTK_PAGE_ORIENTATION_PORTRAIT
        )
        return pageSetup
    }

    /// Dismisses the dialog, or stops printing a PDF document after it, which then ends as cancelled.
    func cancel() {
        g_cancellable_cancel(cancellable)
    }

    // MARK: The dialog

    /// Shows the dialog, over a window if there's one, and passes on what the user chose, `nil` if the user cancelled,
    /// or why the dialog failed.
    func chooseSetup(over window: GTKWindow?, completion: @escaping @Sendable (Result<Setup?, DialogFailure>) -> Void) {
        let dialog = dialog
        let box = CallbackBox<OpaquePointer?> { result in
            var error: UnsafeMutablePointer<GError>?
            if let setup = gtk_print_dialog_setup_finish(dialog, result, &error) {
                completion(.success(Setup(setup)))
                return
            }
            guard let error else {
                completion(.success(nil))
                return
            }
            let isDialogError = error.pointee.domain == gtk_dialog_error_quark()
            let isFailure = !isDialogError || error.pointee.code == Int32(GTK_DIALOG_ERROR_FAILED.rawValue)
            let message = takeMessage(of: error) ?? "unknown error"
            completion(isFailure ? .failure(DialogFailure(message: message)) : .success(nil))
        }
        gtk_print_dialog_setup(dialog, window?.window, cancellable, handlePrintDialog, box.retainedData())
    }

    // MARK: Pages

    /// Prints the page of a webview, with what the user chose, or else with the default settings, and passes on how it
    /// ended.
    func printPage(of view: WebKitView, with setup: Setup?, completion: @escaping @Sendable (Outcome) -> Void) {
        guard let operation = webkit_print_operation_new(view.view) else {
            completion(.failed("WebKit could not print the page"))
            return
        }
        self.operation = operation
        operationCompletion = completion
        if let setup {
            webkit_print_operation_set_print_settings(operation, gtk_print_setup_get_print_settings(setup.setup))
            webkit_print_operation_set_page_setup(operation, gtk_print_setup_get_page_setup(setup.setup))
        }
        else {
            if let settings = savingSettings() {
                webkit_print_operation_set_print_settings(operation, settings)
                g_object_unref(UnsafeMutableRawPointer(settings))
            }
            if let pageSetup = Self.pageSetup(options.orientation) {
                webkit_print_operation_set_page_setup(operation, pageSetup)
                g_object_unref(UnsafeMutableRawPointer(pageSetup))
            }
        }
        let instance = UnsafeMutableRawPointer(operation)
        signals.connect(
            instance,
            "failed",
            handlePrintFailure as @convention(c) (gpointer?, UnsafeMutablePointer<GError>?, gpointer?) -> Void
        )
        signals.connect(instance, "finished", handlePrintFinish as @convention(c) (gpointer?, gpointer?) -> Void)
        webkit_print_operation_print(operation)
    }

    /// WebKit couldn't print the page.
    fileprivate func operationFailed(_ error: UnsafeMutablePointer<GError>?) {
        operationFailure = error?.pointee.message.map { String(cString: $0) } ?? "unknown error"
    }

    /// WebKit finished printing the page, or failing to.
    fileprivate func operationFinished() {
        guard let operation else {
            return
        }
        self.operation = nil
        signals.disconnect(from: UnsafeMutableRawPointer(operation))
        g_object_unref(UnsafeMutableRawPointer(operation))
        let completion = operationCompletion
        operationCompletion = nil
        completion?(operationFailure.map(Outcome.failed) ?? .printed)
    }

    // MARK: PDF documents

    /// Prints a PDF file, with what the user chose, or else to the default printer, and passes on how it ended.
    func printFile(
        _ path: String,
        title: String,
        with setup: Setup?,
        over window: GTKWindow?,
        completion: @escaping @Sendable (Outcome) -> Void
    ) {
        if let setup {
            guard let file = g_file_new_for_path(path) else {
                completion(.failed("\(path) can't be opened"))
                return
            }
            defer { g_object_unref(UnsafeMutableRawPointer(file)) }
            let dialog = dialog
            let box = CallbackBox<OpaquePointer?> { result in
                var error: UnsafeMutablePointer<GError>?
                if gtk_print_dialog_print_file_finish(dialog, result, &error) != 0 {
                    completion(.printed)
                }
                else if let error, error.pointee.domain == gtk_dialog_error_quark(),
                        error.pointee.code != Int32(GTK_DIALOG_ERROR_FAILED.rawValue) {
                    g_error_free(error)
                    completion(.cancelled)
                }
                else {
                    completion(.failed(takeMessage(of: error) ?? "unknown error"))
                }
            }
            gtk_print_dialog_print_file(
                dialog,
                window?.window,
                setup.setup,
                file,
                cancellable,
                handlePrintDialog,
                box.retainedData()
            )
            return
        }
        sendJob(of: path, title: title, completion: completion)
    }

    /// Sends a PDF file to the default printer, or to the printer that saves to files, with a print job.
    private func sendJob(of path: String, title: String, completion: @escaping @Sendable (Outcome) -> Void) {
        let isSaving = options.savingURL != nil
        guard let printer = Self.printer(where: { printer in
            isSaving ? gtk_printer_is_virtual(printer) != 0 && gtk_printer_accepts_pdf(printer) != 0
                : gtk_printer_is_default(printer) != 0
        }) else {
            completion(.failed(isSaving ? "there's no printer that saves to files" : "there's no default printer"))
            return
        }
        defer { g_object_unref(UnsafeMutableRawPointer(printer)) }
        guard gtk_printer_accepts_pdf(printer) != 0 else {
            completion(.failed("the printer \(String(cString: gtk_printer_get_name(printer))) doesn't accept PDF"))
            return
        }
        let settings = savingSettings() ?? gtk_print_settings_new()
        defer { g_object_unref(UnsafeMutableRawPointer(settings)) }
        let pageSetup = Self.pageSetup(options.orientation) ?? gtk_page_setup_new()
        defer { g_object_unref(UnsafeMutableRawPointer(pageSetup)) }
        guard let job = gtk_print_job_new(title, printer, settings, pageSetup) else {
            completion(.failed("a print job could not be created"))
            return
        }
        var error: UnsafeMutablePointer<GError>?
        guard gtk_print_job_set_source_file(job, path, &error) != 0 else {
            g_object_unref(UnsafeMutableRawPointer(job))
            completion(.failed(takeMessage(of: error) ?? "\(path) can't be printed"))
            return
        }
        let box = CallbackBox<UnsafeMutablePointer<GError>?> { error in
            completion(
                error
                    .map { .failed($0.pointee.message.map { String(cString: $0) } ?? "unknown error") } ?? .printed
            )
        }
        // The job keeps itself until it's sent.
        gtk_print_job_send(job, handlePrintJob, box.retainedData(), nil)
        g_object_unref(UnsafeMutableRawPointer(job))
    }

    /// The settings that save to ``Options/savingURL``, as PDF, with GTK's printer that prints to files, or `nil` if
    /// there's no such URL or printer.
    private func savingSettings() -> OpaquePointer? {
        guard let url = options.savingURL,
              let printer = Self
                .printer(where: { gtk_printer_is_virtual($0) != 0 && gtk_printer_accepts_pdf($0) != 0 }),
              let settings = gtk_print_settings_new() else {
            return nil
        }
        defer { g_object_unref(UnsafeMutableRawPointer(printer)) }
        gtk_print_settings_set_printer(settings, gtk_printer_get_name(printer))
        gtk_print_settings_set(settings, "output-uri", url.absoluteString)
        gtk_print_settings_set(settings, "output-file-format", "pdf")
        return settings
    }

    /// The first printer, of those that GTK knows, that `matches` accepts, with a reference that the caller releases,
    /// or `nil` if there's none. GTK's thread waits while GTK asks for them.
    private static func printer(where matches: @escaping (OpaquePointer) -> Bool) -> OpaquePointer? {
        let search = PrinterSearch(matches)
        let data = Unmanaged.passRetained(search).toOpaque()
        gtk_enumerate_printers(handlePrinter, data, releasePrinterSearch, 1)
        return search.found
    }
}

// MARK: - PrinterSearch

/// What `gtk_enumerate_printers` looks for, and what it found.
private final class PrinterSearch {
    /// Whether a printer is the one wanted.
    let matches: (OpaquePointer) -> Bool
    /// The printer found, with a reference.
    var found: OpaquePointer?

    /// Creates a search for the printer that `matches` accepts.
    init(_ matches: @escaping (OpaquePointer) -> Bool) {
        self.matches = matches
    }
}

/// The `GtkPrinterFunc` of a search: keeps the printer that matches, and stops there.
private func handlePrinter(_ printer: OpaquePointer?, _ data: gpointer?) -> gboolean {
    guard let printer, let data else {
        return 0
    }
    let search = Unmanaged<PrinterSearch>.fromOpaque(data).takeUnretainedValue()
    guard search.found == nil, search.matches(printer) else {
        return 0
    }
    g_object_ref(UnsafeMutableRawPointer(printer))
    search.found = printer
    return 1
}

/// Releases a search when GTK no longer needs it.
private func releasePrinterSearch(_ data: gpointer?) {
    if let data {
        Unmanaged<PrinterSearch>.fromOpaque(data).release()
    }
}

/// The `GAsyncReadyCallback` of the print dialog.
private func handlePrintDialog(_ source: UnsafeMutablePointer<GObject>?, _ result: OpaquePointer?, _ data: gpointer?) {
    CallbackBox<OpaquePointer?>.call(data, with: result)
}

/// The `GtkPrintJobCompleteFunc` of a print job.
private func handlePrintJob(_ job: OpaquePointer?, _ data: gpointer?, _ error: UnsafePointer<GError>?) {
    CallbackBox<UnsafeMutablePointer<GError>?>.call(data, with: error.map { UnsafeMutablePointer(mutating: $0) })
}

/// `WebKitPrintOperation::failed`.
private func handlePrintFailure(_ operation: gpointer?, _ error: UnsafeMutablePointer<GError>?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKPrintDialog.self)?.operationFailed(error)
}

/// `WebKitPrintOperation::finished`.
private func handlePrintFinish(_ operation: gpointer?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKPrintDialog.self)?.operationFinished()
}
