import CGTK
import Foundation

// MARK: - GTKPrintDialog

/// Wraps GTK's `GtkPrintDialog` and performs page or PDF printing on ``GTKThread``, where it must be created and used
/// exclusively.
///
/// When available, the dialog delegates to the desktop's print portal and responds asynchronously without blocking the
/// GTK thread. Web pages are printed via WebKit's `WebKitPrintOperation`, while PDF documents are printed via
/// `gtk_print_dialog_print_file` (when using a user-selected setup) or via a `GtkPrintJob` targeting the default
/// printer.
///
/// In a Flatpak, only the portal reaches the printers, and WebKit doesn't know the setup that the portal's dialog gave:
/// WebKit saves the page as a PDF document in the sandbox, which then goes to the portal as any other.
final class GTKPrintDialog: @unchecked Sendable {
    /// Result of a print operation.
    enum Outcome: Sendable, Equatable {
        case printed
        case cancelled
        /// Printing failed with the given error description.
        case failed(String)
    }

    /// Configuration options for the print dialog and print job.
    struct Options: Sendable {
        /// Initial page orientation shown in the dialog, or `nil` to use the system default.
        var orientation: PrintOrientation?
        /// Title shown in the dialog's title bar, or `nil` to use the system default.
        var title: String?
        /// Destination PDF path for GTK's print-to-file virtual printer, bypassing the dialog and physical printers
        /// (used by tests).
        var savingURL: URL?
    }

    /// Holds the printer, print settings, and page setup chosen by the user in the print dialog.
    final class Setup: @unchecked Sendable {
        /// Retained reference to the underlying GTK print setup.
        fileprivate let setup: OpaquePointer

        /// Wraps an already-retained GTK print setup.
        fileprivate init(_ setup: OpaquePointer) {
            self.setup = setup
        }

        /// Releases the GTK print setup on the GTK thread.
        deinit {
            let setup = Int(bitPattern: setup)
            GTKThread.post {
                if let setup = OpaquePointer(bitPattern: setup) {
                    gtk_print_setup_unref(setup)
                }
            }
        }
    }

    /// The underlying `GtkPrintDialog`.
    private let dialog: OpaquePointer
    /// Cancels an active print dialog or subsequent PDF print operation.
    private let cancellable: UnsafeMutablePointer<GCancellable>
    /// Configuration options for the dialog and print job.
    private let options: Options
    /// Receives WebKit signals during page printing.
    private lazy var signals = SignalReceiver(self)
    /// The active `WebKitPrintOperation` while printing a web page.
    private var operation: OpaquePointer?
    /// Error message recorded if the WebKit print operation fails.
    private var operationFailure: String?
    /// Completion handler called when the WebKit print operation finishes.
    private var operationCompletion: (@Sendable (Outcome) -> Void)?

    /// Creates a print dialog on the GTK thread without presenting it yet.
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

    /// Releases the underlying GTK objects on the GTK thread.
    deinit {
        releaseOnGTKThread(UnsafeMutableRawPointer(dialog), cancellable)
    }

    /// Returns a GTK page setup configured for `orientation`, or `nil` to use the system default.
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

    /// Dismisses the open dialog or aborts an in-flight PDF print operation, reporting cancellation.
    func cancel() {
        g_cancellable_cancel(cancellable)
    }

    // MARK: The dialog

    /// Presents the print dialog (optionally modal to `window`) and returns the user's chosen setup, `nil` if
    /// cancelled, or a failure reason.
    func chooseSetup(over window: GTKWindow?, completion: @escaping @Sendable (Result<Setup?, DialogFailure>) -> Void) {
        let dialog = dialog
        let box = CallbackBox<OpaquePointer?> { result in
            var error: UnsafeMutablePointer<GError>?
            if let setup = gtk_print_dialog_setup_finish(dialog, result, &error) {
                completion(.success(Setup(setup)))
                return
            }
            completion(DialogFailure(error).map(Result.failure) ?? .success(nil))
        }
        gtk_print_dialog_setup(dialog, window?.window, cancellable, handleAsyncResult, box.retainedData())
    }

    // MARK: Pages

    /// Prints `view`'s page using `setup` (or default settings if `nil`) and reports the outcome.
    ///
    /// - Parameters:
    ///   - view: The view with the page.
    ///   - setup: What the user chose in the dialog, or `nil` when there was none.
    ///   - window: The window that the portal's dialogs belong to.
    ///   - completion: Receives the outcome on the GTK thread.
    func printPage(
        of view: WebKitView,
        with setup: Setup?,
        over window: GTKWindow?,
        completion: @escaping @Sendable (Outcome) -> Void
    ) {
        guard let setup else {
            let settings = savingSettings()
            let pageSetup = Self.pageSetup(options.orientation)
            defer {
                settings.map { g_object_unref(UnsafeMutableRawPointer($0)) }
                pageSetup.map { g_object_unref(UnsafeMutableRawPointer($0)) }
            }
            printPage(of: view, settings: settings, pageSetup: pageSetup, completion: completion)
            return
        }
        let settings = gtk_print_setup_get_print_settings(setup.setup)
        let pageSetup = gtk_print_setup_get_page_setup(setup.setup)
        guard Sandbox.isFlatpak else {
            printPage(of: view, settings: settings, pageSetup: pageSetup, completion: completion)
            return
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "SwiftDuet-print-\(UUID().uuidString).pdf")
        guard let saving = Self.settings(savingTo: url, from: settings) else {
            completion(.failed("there's no printer that saves to files"))
            return
        }
        defer { g_object_unref(UnsafeMutableRawPointer(saving)) }
        let path = url.path(percentEncoded: false)
        let finish: @Sendable (Outcome) -> Void = { outcome in
            try? FileManager.default.removeItem(atPath: path)
            completion(outcome)
        }
        printPage(of: view, settings: saving, pageSetup: pageSetup) { [self] outcome in
            guard outcome == .printed else {
                finish(outcome)
                return
            }
            printFile(path, title: url.lastPathComponent, with: setup, over: window, completion: finish)
        }
    }

    /// Prints `view`'s page with GTK's `settings` and `pageSetup`, or WebKit's own where they're `nil`, and reports the
    /// outcome.
    private func printPage(
        of view: WebKitView,
        settings: OpaquePointer?,
        pageSetup: OpaquePointer?,
        completion: @escaping @Sendable (Outcome) -> Void
    ) {
        guard let operation = webkit_print_operation_new(view.view) else {
            completion(.failed("WebKit could not print the page"))
            return
        }
        self.operation = operation
        operationCompletion = completion
        if let settings {
            webkit_print_operation_set_print_settings(operation, settings)
        }
        if let pageSetup {
            webkit_print_operation_set_page_setup(operation, pageSetup)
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

    /// Records the failure message when WebKit fails to print the page.
    fileprivate func operationFailed(_ error: UnsafeMutablePointer<GError>?) {
        operationFailure = error.map { message(of: $0) } ?? "unknown error"
    }

    /// Cleans up after WebKit finishes printing (successfully or with an error) and invokes the completion handler.
    fileprivate func operationFinished() {
        guard let operation else {
            return
        }
        self.operation = nil
        signals.disconnect(from: UnsafeMutableRawPointer(operation))
        g_object_unref(UnsafeMutableRawPointer(operation))
        operationCompletion.take()?(operationFailure.map(Outcome.failed) ?? .printed)
    }

    // MARK: PDF documents

    /// Prints a PDF file using `setup` (or directly to the default/file printer if `nil`) and reports the outcome.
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
                else {
                    completion(DialogFailure(error).map { .failed($0.message) } ?? .cancelled)
                }
            }
            gtk_print_dialog_print_file(
                dialog,
                window?.window,
                setup.setup,
                file,
                cancellable,
                handleAsyncResult,
                box.retainedData()
            )
            return
        }
        sendJob(of: path, title: title, completion: completion)
    }

    /// Submits a PDF file directly to the default printer (or to the print-to-file printer when saving) via a print
    /// job.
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
        let box = CallbackBox<UnsafePointer<GError>?> { error in
            completion(error.map { .failed(message(of: $0)) } ?? .printed)
        }
        // `GtkPrintJob` retains itself until transmission completes.
        gtk_print_job_send(job, handlePrintJob, box.retainedData(), nil)
        g_object_unref(UnsafeMutableRawPointer(job))
    }

    /// Returns GTK print settings configured to save as PDF to ``Options/savingURL``, or `nil` if no URL or file
    /// printer is available.
    private func savingSettings() -> OpaquePointer? {
        options.savingURL.flatMap { Self.settings(savingTo: $0) }
    }

    /// Returns GTK print settings, which the caller must unref, that save a PDF document to `url`, or `nil` if there's
    /// no printer that saves to files.
    ///
    /// - Parameters:
    ///   - url: Where to save it.
    ///   - chosen: Settings for the printer that the document goes to afterwards, or `nil` for none. The pages, the
    ///     scale and the paper are the document's, and the rest, such as the copies, is left to that printer, which
    ///     would otherwise do it twice. When the user chose to save to a file, nothing does it afterwards, and all of
    ///     it is the document's.
    static func settings(savingTo url: URL, from chosen: OpaquePointer? = nil) -> OpaquePointer? {
        guard let printer = printer(where: { gtk_printer_is_virtual($0) != 0 && gtk_printer_accepts_pdf($0) != 0 }),
              let settings = chosen.map({ gtk_print_settings_copy($0) }) ?? gtk_print_settings_new() else {
            return nil
        }
        defer { g_object_unref(UnsafeMutableRawPointer(printer)) }
        if gtk_print_settings_get(settings, "output-uri") == nil {
            for key in ["n-copies", "collate", "reverse", "page-set", "number-up", "number-up-layout"] {
                gtk_print_settings_unset(settings, key)
            }
        }
        gtk_print_settings_set_printer(settings, gtk_printer_get_name(printer))
        gtk_print_settings_set(settings, "output-uri", url.absoluteString)
        gtk_print_settings_set(settings, "output-file-format", "pdf")
        return settings
    }

    /// Synchronously searches GTK's known printers on the GTK thread and returns a retained reference to the first
    /// matching printer, or `nil` if none matches.
    private static func printer(where matches: @escaping (OpaquePointer) -> Bool) -> OpaquePointer? {
        let search = PrinterSearch(matches)
        let data = Unmanaged.passRetained(search).toOpaque()
        gtk_enumerate_printers(handlePrinter, data, releasePrinterSearch, 1)
        return search.found
    }
}

// MARK: - PrinterSearch

/// State passed to `gtk_enumerate_printers` to match and capture a target printer.
private final class PrinterSearch {
    /// Predicate tested against each enumerated printer.
    let matches: (OpaquePointer) -> Bool
    /// Retained reference to the first matching printer found, if any.
    var found: OpaquePointer?

    /// Creates a printer search using the given predicate.
    init(_ matches: @escaping (OpaquePointer) -> Bool) {
        self.matches = matches
    }
}

/// `GtkPrinterFunc` callback that retains the first matching printer and stops enumeration.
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

/// Destroys the search context once GTK finishes printer enumeration.
private func releasePrinterSearch(_ data: gpointer?) {
    if let data {
        Unmanaged<PrinterSearch>.fromOpaque(data).release()
    }
}

/// `GtkPrintJobCompleteFunc` for `GtkPrintJob` completion.
private func handlePrintJob(_ job: OpaquePointer?, _ data: gpointer?, _ error: UnsafePointer<GError>?) {
    CallbackBox<UnsafePointer<GError>?>.call(data, with: error)
}

/// Handler for the `WebKitPrintOperation::failed` signal.
private func handlePrintFailure(_ operation: gpointer?, _ error: UnsafeMutablePointer<GError>?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKPrintDialog.self)?.operationFailed(error)
}

/// Handler for the `WebKitPrintOperation::finished` signal.
private func handlePrintFinish(_ operation: gpointer?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKPrintDialog.self)?.operationFinished()
}
