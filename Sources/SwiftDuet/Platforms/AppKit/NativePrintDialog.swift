import AppKit
import PDFKit

// MARK: - NativePrintDialog

/// macOS ``PrintDialog`` backed by `NSPrintOperation` (using ``PrintWebView`` for web pages or PDFKit for PDF
/// documents), presented as a window sheet.
///
/// Operations never use `runOperation()` because dialogs run inside a main-actor task, and a blocking nested modal run
/// loop would prevent other main-actor tasks (including the JS bridge) from executing until dismissed.
@MainActor
final class NativePrintDialog: NSObject, PlatformPrintDialog {
    /// Print dialog configuration and target document.
    let dialog: PrintDialog
    /// Owning window that initiated printing.
    private weak var owner: Window?
    /// Type name of the owning window, used in log messages.
    private let ownerName: String
    /// Hidden webview used to load a web page for printing, if any.
    private var webView: PrintWebView?
    /// AppKit window hosting the print sheet while active.
    private weak var sheetWindow: NSWindow?
    /// The window that holds the sheet when the dialog's window isn't on the screen, while the operation runs
    /// (``SheetHost``).
    private var hostWindow: NSWindow?
    /// What to call when printing ends; `nil` before it starts and after it ended.
    private var completion: (@MainActor (PrintOutcome) -> Void)?
    /// Optional PDF output URL bypassing print panels and physical printers (used by tests).
    var savingURL: URL?

    /// Creates a print dialog for `owner` without presenting it yet.
    init(_ dialog: PrintDialog, owner: Window) {
        self.dialog = dialog
        self.owner = owner
        ownerName = String(describing: type(of: owner))
    }

    /// Print settings built from ``NSPrintInfo/shared`` with dialog-specific orientation and output overrides.
    var printInfo: NSPrintInfo {
        // Copying NSPrintInfo always yields an NSPrintInfo.
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        switch dialog.appKit.orientation {
        case .portrait?: info.orientation = .portrait
        case .landscape?: info.orientation = .landscape
        case nil: break
        }
        if let savingURL {
            info.jobDisposition = .save
            info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = savingURL
        }
        return info
    }

    // MARK: Running

    /// Prepares the document and runs the print operation as a sheet on `window`.
    func run(on window: NativeWindow, completion: @escaping @MainActor (PrintOutcome) -> Void) {
        self.completion = completion
        switch dialog.document {
        case let .pdf(data):
            run(PDFDocument(data: data), on: window, describing: "the PDF document")
        case let .pdfFile(url):
            guard url.isFileURL else {
                programmingError("\(ownerName): a PDF document to print needs a file URL, but received \(url)")
                end(with: .failed)
                return
            }
            run(PDFDocument(url: url), on: window, describing: url.path)
        case .page:
            guard let owner, let source = PageSource(printing: dialog.document, windowName: ownerName) else {
                end(with: .failed)
                return
            }
            let info = printInfo
            let webView = PrintWebView(
                source: source,
                owner: owner,
                size: info.paperSize,
                printsBackgrounds: dialog.appKit.printsBackgrounds
            )
            self.webView = webView
            webView.load { [weak self, weak window] loaded in
                guard let self, let window else {
                    return
                }
                guard loaded else {
                    end(with: .failed)
                    return
                }
                let operation = webView.webView.printOperation(with: info)
                // Assign a non-empty frame to WebKit's print view so it does not print blank pages.
                operation.view?.frame = CGRect(origin: .zero, size: info.paperSize)
                run(operation, on: window)
            }
        }
    }

    /// Runs the print operation for `document`, logging `name` if reading fails.
    private func run(_ document: PDFDocument?, on window: NativeWindow, describing name: String) {
        let settings = dialog.appKit
        let scaling: PDFPrintScalingMode =
            switch settings.pdfScaling {
            case .none: .pageScaleNone
            case .toFit: .pageScaleToFit
            case .downToFit: .pageScaleDownToFit
            }
        guard let document,
              let operation = document.printOperation(
                  for: printInfo,
                  scalingMode: scaling,
                  autoRotate: settings.rotatesPDFPages
              ) else {
            SDLogger.swiftDuet.warning("\(ownerName): \(name) could not be read as a PDF document to print")
            end(with: .failed)
            return
        }
        run(operation, on: window)
    }

    /// Runs `operation` as a sheet of `window`, after restoring it if it's minimised, or of a ``SheetHost`` if it isn't
    /// on the screen, as a status item's window, in a popover, never is.
    private func run(_ operation: NSPrintOperation, on window: NativeWindow) {
        guard completion != nil else {
            return
        }
        let settings = dialog.appKit
        if let title = settings.jobTitle {
            operation.jobTitle = title
        }
        operation.showsPrintPanel = settings.showsPrintPanel && savingURL == nil
        operation.showsProgressPanel = settings.showsProgressPanel && savingURL == nil
        operation.printPanel.options.formUnion([.showsPaperSize, .showsOrientation, .showsScaling, .showsPreview])
        var sheetWindow = window.window
        if !SheetHost.canHoldSheet(sheetWindow) {
            sheetWindow = SheetHost.make()
            hostWindow = sheetWindow
        }
        if sheetWindow.isMiniaturized {
            sheetWindow.deminiaturize(nil)
        }
        self.sheetWindow = sheetWindow
        operation.runModal(
            for: sheetWindow,
            delegate: self,
            didRun: #selector(printOperationDidRun(_:success:contextInfo:)),
            contextInfo: nil
        )
    }

    /// AppKit print completion callback, forwarded to `@MainActor` because printing may complete on a background
    /// thread.
    @objc private nonisolated func printOperationDidRun(
        _ operation: NSPrintOperation,
        success: Bool,
        contextInfo: UnsafeMutableRawPointer?
    ) {
        Task { @MainActor in
            end(with: success ? .printed : .cancelled)
        }
    }

    /// Cancels an active print sheet programmatically.
    func cancel() {
        guard completion != nil else {
            return
        }
        // Ending the sheet aborts the print operation and triggers its completion callback first.
        if let sheetWindow, let sheet = sheetWindow.attachedSheet {
            sheetWindow.endSheet(sheet, returnCode: .cancel)
        }
        end(with: .cancelled)
    }

    /// Passes on the outcome, the first time it's called, releases the webview, and closes the window that held the
    /// sheet, if the dialog made one.
    private func end(with outcome: PrintOutcome) {
        let completion = completion
        self.completion = nil
        webView?.tearDown()
        webView = nil
        if let hostWindow {
            self.hostWindow = nil
            SheetHost.close(hostWindow)
        }
        completion?(outcome)
    }
}
