import Foundation
import WindowsLayerBindings

// MARK: - NativePrintDialog

/// A ``PrintDialog`` on Windows: the system's dialog, `PrintDlgEx`, over the window, and the document printed by a
/// hidden ``PrintWebView2`` with what the user chose.
///
/// The document loads while the dialog is shown, so that it's ready, or nearly, when the user chooses to print.
@MainActor
final class NativePrintDialog: PlatformPrintDialog {
    /// What to print, and how.
    let dialog: PrintDialog
    /// The window that prints.
    private weak var owner: Window?
    /// The name of the window that prints, for log messages.
    private let ownerName: String
    /// The system's dialog, while it's shown.
    private var systemDialog: Win32PrintDialog?
    /// The webview that loads the document.
    private var webView: PrintWebView2?
    /// Whether the document loaded, once it's known.
    private var isLoaded: Bool?
    /// What the user chose, once they did.
    private var chosen: Win32PrintSettings?
    /// Whether the document has been given to the printer.
    private var isPrinting = false
    /// What to call when printing ends; `nil` before it starts and after it ended.
    private var completion: (@MainActor (PrintOutcome) -> Void)?

    /// Creates the dialog that prints for `owner`, without showing it.
    init(_ dialog: PrintDialog, owner: Window) {
        self.dialog = dialog
        self.owner = owner
        ownerName = String(describing: type(of: owner))
    }

    /// What the application asks of every print, before the user chooses the printer: the orientation, the backgrounds,
    /// the header and the footer, and the scale, which is kept within WebView2's range.
    var requestedSettings: Win32PrintSettings {
        let settings = dialog.win32
        var requested = Win32PrintSettings()
        requested.orientation = switch settings.orientation {
        case .portrait?: .portrait
        case .landscape?: .landscape
        case nil: .default
        }
        requested.printsBackgrounds = settings.printsBackgrounds
        requested.printsHeaderAndFooter = settings.printsHeaderAndFooter
        if !(0.1 ... 2).contains(settings.scaleFactor) {
            programmingError(
                "\(ownerName): a print's scale factor must be from 0.1 to 2, but is \(settings.scaleFactor)"
            )
        }
        requested.scaleFactor = min(max(settings.scaleFactor, 0.1), 2)
        return requested
    }

    // MARK: Running

    /// Starts loading the document, and shows the system's dialog over `window`, unless the dialog's settings say not
    /// to.
    func run(on window: NativeWindow, completion: @escaping @MainActor (PrintOutcome) -> Void) {
        self.completion = completion
        guard let owner,
              let source = PageSource(printing: dialog.document, windowName: ownerName),
              let webView = PrintWebView2(source: source, owner: owner) else {
            end(with: .failed)
            return
        }
        let requested = requestedSettings
        self.webView = webView
        webView.load { [weak self] loaded in
            self?.isLoaded = loaded
            self?.printIfReady()
        }
        guard dialog.win32.showsDialog else {
            chosen = requested
            printIfReady()
            return
        }
        let systemDialog = Win32PrintDialog(orientation: requested.orientation)
        self.systemDialog = systemDialog
        systemDialog.show(over: window.window) { [weak self] result in
            guard let self else {
                return
            }
            self.systemDialog = nil
            switch result {
            case let .success(settings?):
                var settings = settings
                settings.printsBackgrounds = requested.printsBackgrounds
                settings.printsHeaderAndFooter = requested.printsHeaderAndFooter
                settings.scaleFactor = requested.scaleFactor
                chosen = settings
                printIfReady()
            case .success(nil):
                end(with: .cancelled)
            case let .failure(error):
                SDLogger.swiftDuet.warning("\(ownerName): the print dialog could not be shown: \(error)")
                end(with: .failed)
            }
        }
    }

    /// Prints, once the user has chosen and the document has loaded.
    private func printIfReady() {
        guard completion != nil, !isPrinting, let chosen, let isLoaded else {
            return
        }
        guard isLoaded, let control = webView?.control else {
            end(with: .failed)
            return
        }
        isPrinting = true
        control.print(chosen) { [weak self] status in
            guard let self else {
                return
            }
            switch status {
            case .succeeded:
                end(with: .printed)
            case .printerUnavailable:
                SDLogger.swiftDuet.warning(
                    "\(ownerName): the printer \(chosen.printerName ?? "by default") is unavailable"
                )
                end(with: .failed)
            case let .failed(error):
                SDLogger.swiftDuet.warning("\(ownerName): the document could not be printed: \(error)")
                end(with: .failed)
            }
        }
    }

    /// Dismisses the dialog, as if the user had cancelled it.
    func cancel() {
        guard completion != nil else {
            return
        }
        systemDialog?.cancel()
        end(with: .cancelled)
    }

    /// Passes on the outcome, the first time it's called, and destroys the webview.
    private func end(with outcome: PrintOutcome) {
        let completion = completion
        self.completion = nil
        webView?.tearDown()
        webView = nil
        completion?(outcome)
    }
}
