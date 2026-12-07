import Foundation

// MARK: - NativePrintDialog

/// A ``PrintDialog`` on Linux: GTK's print dialog over the window, and the document printed with what the user chose, a
/// page by a hidden ``PrintWebKitView`` and a PDF document by GTK.
///
/// The dialog is a ``GTKPrintDialog``, on GTK's thread. A page loads while the dialog is shown, so that it's ready, or
/// nearly, when the user chooses to print.
@MainActor
final class NativePrintDialog: PlatformPrintDialog {
    /// What the user chose in the dialog: nothing yet, or the setup, `nil` without the dialog.
    private enum Choice {
        case pending
        case chosen(GTKPrintDialog.Setup?)
    }

    /// What to print, and how.
    let dialog: PrintDialog
    /// The window that prints.
    private weak var owner: Window?
    /// The name of the window that prints, for log messages.
    private let ownerName: String
    /// GTK's dialog, once it's created.
    private var printer: GTKPrintDialog?
    /// The webview that loads a page to print, while there's one.
    private var webView: PrintWebKitView?
    /// The PDF file to print, and whether it was written for printing, and is removed afterwards.
    private var file: (path: String, isTemporary: Bool)?
    /// Whether the document loaded, once it's known.
    private var isLoaded: Bool?
    /// What the user chose.
    private var choice = Choice.pending
    /// Whether the document has been given to the printer.
    private var isPrinting = false
    /// What to call when printing ends; `nil` before it starts and after it ended.
    private var completion: (@MainActor (PrintOutcome) -> Void)?
    /// A PDF file that the document is saved to instead of a printer, without the dialog. Tests set it.
    var savingURL: URL?

    /// Creates the dialog that prints for `owner`, without showing it.
    init(_ dialog: PrintDialog, owner: Window) {
        self.dialog = dialog
        self.owner = owner
        ownerName = String(describing: type(of: owner))
    }

    // MARK: Running

    /// Starts loading the document, and shows GTK's dialog over `window`, unless the dialog's settings say not to.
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

    /// Starts loading a page, or finds the file of a PDF document, writing it if it's in memory. Returns whether the
    /// document can be printed.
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

    /// Whether a file starts as a PDF document does. A printer may take any file as it is, so what isn't a PDF document
    /// fails here, as it does on the other platforms.
    private static func isPDF(atPath path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return false
        }
        defer { try? handle.close() }
        let start = (try? handle.read(upToCount: 5)) ?? Data()
        return start == Data("%PDF-".utf8)
    }

    /// Takes what the user chose in the dialog.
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

    /// Prints, once the user has chosen and the document has loaded.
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

    /// Passes on how printing ended.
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

    /// Dismisses the dialog, as if the user had cancelled it.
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

    /// Passes on the outcome, the first time it's called, destroys the webview, and removes a file written for
    /// printing.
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
