import AppKit
import PDFKit

// MARK: - NativePrintDialog

/// A ``PrintDialog`` on macOS: an `NSPrintOperation` of a ``PrintWebView`` for a page, or of PDFKit for a PDF document,
/// run as a sheet of the window.
///
/// The operation is never run with `run()`. A dialog is shown by a main-actor task, and the nested run loop of
/// `run()` wouldn't run any other until the user answered: the bridge would stop.
@MainActor
final class NativePrintDialog: NSObject, PlatformPrintDialog {
    /// What to print, and how.
    let dialog: PrintDialog
    /// The window that prints.
    private weak var owner: Window?
    /// The name of the window that prints, for log messages.
    private let ownerName: String
    /// The webview that loads a page to print, while there's one.
    private var webView: PrintWebView?
    /// The AppKit window that the sheet belongs to, while the operation runs.
    private weak var sheetWindow: NSWindow?
    /// The window that holds the sheet when the dialog's window isn't on the screen, while the operation runs
    /// (``SheetHost``).
    private var hostWindow: NSWindow?
    /// What to call when printing ends; `nil` before it starts and after it ended.
    private var completion: (@MainActor (PrintOutcome) -> Void)?
    /// A PDF file that the document is saved to instead of a printer, without panels. Tests set it.
    var savingURL: URL?

    /// Creates the dialog that prints for `owner`, without showing it.
    init(_ dialog: PrintDialog, owner: Window) {
        self.dialog = dialog
        self.owner = owner
        ownerName = String(describing: type(of: owner))
    }

    /// The print settings of the dialog's macOS settings, starting from the application's shared ones.
    var printInfo: NSPrintInfo {
        // NSPrintInfo's copy is always an NSPrintInfo.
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

    /// Prepares the document, then runs the operation as a sheet of `window`.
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
                // Without a frame, WebKit's printing view has no size, and prints blank pages.
                operation.view?.frame = CGRect(origin: .zero, size: info.paperSize)
                run(operation, on: window)
            }
        }
    }

    /// Runs the print operation of a PDF document, or fails if it couldn't be read; `name` names it in the log.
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

    /// AppKit's answer: whether the document was printed.
    ///
    /// AppKit may print, and answer, on a thread of its own, so the answer is passed to the main actor.
    @objc private nonisolated func printOperationDidRun(
        _ operation: NSPrintOperation,
        success: Bool,
        contextInfo: UnsafeMutableRawPointer?
    ) {
        Task { @MainActor in
            end(with: success ? .printed : .cancelled)
        }
    }

    /// Dismisses the dialog, as if the user had cancelled it.
    func cancel() {
        guard completion != nil else {
            return
        }
        // Ending the sheet ends the operation, whose answer comes first.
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
