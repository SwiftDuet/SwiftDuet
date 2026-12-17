import Foundation

// MARK: - NativePrintDialog

/// Linux ``PrintDialog`` implementation that presents GTK's print dialog over the window and prints either a web page
/// (via a hidden ``PrintWebKitView``) or a PDF file (via GTK).
///
/// The underlying ``GTKPrintDialog`` runs on the GTK thread. Web pages load concurrently while the print dialog is
/// displayed so printing can begin immediately once the user confirms.
@MainActor
final class NativePrintDialog: PlatformPrintDialog {
    /// Tracks whether the user has responded to the print dialog (`nil` when no dialog was shown).
    private enum Choice {
        case pending
        case chosen(GTKPrintDialog.Setup?)
    }

    /// Print dialog configuration and target document.
    let dialog: PrintDialog
    /// Owning window that initiated printing.
    private weak var owner: Window?
    /// Type name of the owning window, used in log messages.
    private let ownerName: String
    /// Underlying GTK print dialog once created.
    private var printer: GTKPrintDialog?
    /// Hidden WebKit view used to load a web page for printing, when printing a page.
    private var webView: PrintWebKitView?
    /// PDF path to print, and whether it is a temporary file that should be deleted afterwards.
    private var file: (path: String, isTemporary: Bool)?
    /// Whether the page or PDF document finished loading successfully.
    private var isLoaded: Bool?
    /// User's chosen print setup, if any.
    private var choice = Choice.pending
    /// Whether submission to the printer has started.
    private var isPrinting = false
    /// Completion callback invoked when printing ends; `nil` before start and after completion.
    private var completion: (@MainActor (PrintOutcome) -> Void)?
    /// Optional PDF output path bypassing the dialog and physical printers (used by tests).
    var savingURL: URL?

    /// Creates a native print dialog for `owner` without presenting it yet.
    init(_ dialog: PrintDialog, owner: Window) {
        self.dialog = dialog
        self.owner = owner
        ownerName = String(describing: type(of: owner))
    }

    // MARK: Running

    /// Begins loading the document and presents GTK's print dialog over `window` unless configured to print silently.
    func run(on window: NativeWindow, completion: @escaping @MainActor (PrintOutcome) -> Void) {
        self.completion = completion
        let settings = dialog.gtk
        var options = GTKPrintDialog.Options()
        options.orientation = settings.orientation
        options.title = settings.title
        options.savingURL = savingURL
        let printerOptions = options
        let printer = GTKThread.sync {
            GTKPrintDialog(printerOptions)
        }
        self.printer = printer
        guard prepare(dialog.document, printsBackgrounds: settings.printsBackgrounds) else {
            end(with: .failed)
            return
        }
        guard settings.showsDialog, savingURL == nil else {
            choice = .chosen(nil)
            printIfReady()
            return
        }
        let parent = window.window
        GTKThread.post { [weak self] in
            printer.chooseSetup(over: parent) { result in
                Task { @MainActor in
                    self?.chosen(result)
                }
            }
        }
    }

    /// Prepares the document for printing (loading a web page or validating/writing a PDF file). Returns `false` if the
    /// document could not be prepared.
    private func prepare(_ document: PrintDocument, printsBackgrounds: Bool) -> Bool {
        switch document {
        case .page:
            guard let owner, let source = PageSource(printing: document, windowName: ownerName) else {
                return false
            }
            let webView = PrintWebKitView(source: source, owner: owner, printsBackgrounds: printsBackgrounds)
            self.webView = webView
            webView.load { [weak self] loaded in
                self?.isLoaded = loaded
                self?.printIfReady()
            }
        case let .pdf(data):
            let url = FileManager.default.temporaryDirectory.appending(path: "SwiftDuet-print-\(UUID().uuidString).pdf")
            do {
                try data.write(to: url)
            }
            catch {
                SDLogger.swiftDuet.warning("\(ownerName): the PDF document to print could not be written: \(error)")
                return false
            }
            file = (url.path(percentEncoded: false), true)
            isLoaded = true
        case let .pdfFile(url):
            guard url.isFileURL else {
                programmingError("\(ownerName): a PDF document to print needs a file URL, but received \(url)")
                return false
            }
            file = (url.path(percentEncoded: false), false)
            isLoaded = true
        }
        if let file, !Self.isPDF(atPath: file.path) {
            SDLogger.swiftDuet.warning(
                "\(ownerName): \(file.isTemporary ? "the document" : file.path) can't be read as a PDF document to print"
            )
            return false
        }
        return true
    }

    /// Checks for a `%PDF-` header so invalid files fail consistently across platforms even if a printer accepts raw
    /// data.
    private static func isPDF(atPath path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return false
        }
        defer { try? handle.close() }
        let start = (try? handle.read(upToCount: 5)) ?? Data()
        return start == Data("%PDF-".utf8)
    }

    /// Handles the user's print dialog response.
    private func chosen(_ result: Result<GTKPrintDialog.Setup?, DialogFailure>) {
        switch result {
        case let .success(setup?):
            choice = .chosen(setup)
            printIfReady()
        case .success(nil):
            end(with: .cancelled)
        case let .failure(failure):
            SDLogger.swiftDuet.warning("\(ownerName): the print dialog could not be shown: \(failure)")
            end(with: .failed)
        }
    }

    /// Starts printing once both the user's dialog choice and the loaded document are ready.
    private func printIfReady() {
        guard completion != nil, !isPrinting, case let .chosen(setup) = choice, let isLoaded, let printer else {
            return
        }
        guard isLoaded else {
            end(with: .failed)
            return
        }
        isPrinting = true
        let finished: @Sendable (GTKPrintDialog.Outcome) -> Void = { [weak self] outcome in
            Task { @MainActor in
                self?.printed(outcome)
            }
        }
        if let view = webView?.view {
            GTKThread.post {
                printer.printPage(of: view, with: setup, completion: finished)
            }
        }
        else if let file {
            let parent = owner?.native?.window
            let title = URL(fileURLWithPath: file.path).lastPathComponent
            GTKThread.post {
                printer.printFile(file.path, title: title, with: setup, over: parent, completion: finished)
            }
        }
    }

    /// Handles completion of the print job.
    private func printed(_ outcome: GTKPrintDialog.Outcome) {
        switch outcome {
        case .printed:
            end(with: .printed)
        case .cancelled:
            end(with: .cancelled)
        case let .failed(reason):
            SDLogger.swiftDuet.warning("\(ownerName): the document could not be printed: \(reason)")
            end(with: .failed)
        }
    }

    /// Cancels an active print dialog or print job programmatically.
    func cancel() {
        guard completion != nil else {
            return
        }
        if let printer {
            GTKThread.post {
                printer.cancel()
            }
        }
        end(with: .cancelled)
    }

    /// Completes the print operation on first call, tears down any hidden webview, and deletes temporary PDF files.
    private func end(with outcome: PrintOutcome) {
        let completion = completion
        self.completion = nil
        webView?.tearDown()
        webView = nil
        if let file, file.isTemporary {
            try? FileManager.default.removeItem(atPath: file.path)
        }
        file = nil
        completion?(outcome)
    }
}
