import Foundation
import WindowsLayer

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
    /// The layer's print dialog, while it's shown.
    private var layerDialog: OpaquePointer?
    /// The webview that loads the document.
    private var webView: PrintWebView2?
    /// Whether the document loaded, once it's known.
    private var isLoaded: Bool?
    /// What the user chose, once they did.
    private var chosen: PrintSettings?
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

    isolated deinit {
        releaseLayerDialog()
    }

    /// What the application asks of every print, before the user chooses the printer: the orientation, the backgrounds,
    /// the header and the footer, and the scale, which is kept within WebView2's range.
    var requestedSettings: PrintSettings {
        let settings = dialog.win32
        var requested = PrintSettings()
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
        // `min` and `max` give back a NaN, which isn't within the range, so it's the default scale instead.
        requested.scaleFactor = settings.scaleFactor.isNaN ? 1 : min(max(settings.scaleFactor, 0.1), 2)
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
        guard let layerWindow = window.layerWindow else {
            end(with: .cancelled)
            return
        }
        let layerDialog = WLPrintDialogCreate(requested.orientation.layerValue)
        self.layerDialog = layerDialog
        let answer = Completion<Result<PrintSettings?, WindowsError>> { [weak self] result in
            guard let self else {
                return
            }
            releaseLayerDialog()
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
        WLPrintDialogShow(layerDialog, layerWindow, finishPrintDialog, answer.context)
    }

    /// Prints, once the user has chosen and the document has loaded.
    private func printIfReady() {
        guard completion != nil, !isPrinting, let chosen, let isLoaded else {
            return
        }
        guard isLoaded, let webView else {
            end(with: .failed)
            return
        }
        isPrinting = true
        webView.print(chosen) { [weak self] status, error in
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
            case .failed:
                SDLogger.swiftDuet.warning("\(ownerName): the document could not be printed: \(error)")
                end(with: .failed)
            }
        }
    }

    /// Dismisses the dialog, as if the user had cancelled it. If it isn't shown yet, it won't be.
    func cancel() {
        guard completion != nil else {
            return
        }
        if let layerDialog {
            WLPrintDialogCancel(layerDialog)
        }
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

    /// Releases the layer's print dialog, which ends when it's no longer shown.
    private func releaseLayerDialog() {
        if let layerDialog {
            self.layerDialog = nil
            WLPrintDialogRelease(layerDialog)
        }
    }
}

/// Receives the answer of a print dialog: what the user chose, `nil` if the dialog was dismissed, or the system's
/// error.
private func finishPrintDialog(
    _ context: UnsafeMutableRawPointer,
    _ result: WLResult,
    _ settings: UnsafePointer<WLPrintSettings>?
) {
    let error = WindowsError(result: result)
    guard result >= 0 || error.isCancelled else {
        Completion<Result<PrintSettings?, WindowsError>>.finish(context, with: .failure(error))
        return
    }
    let chosen = settings.map { PrintSettings($0.pointee) }
    Completion<Result<PrintSettings?, WindowsError>>.finish(context, with: .success(chosen))
}

// MARK: - PrintSettings

/// How a page is printed, as the layer takes it: what the user chose in a print dialog, and what the application asks.
/// Its texts are Swift's, so that it can go from the windows' thread to the main actor.
struct PrintSettings: Sendable, Equatable {
    /// The orientation of the paper.
    enum Orientation: Sendable, Equatable {
        /// The printer's own.
        case `default`
        case portrait
        case landscape
    }

    /// Whether both sides of the paper are printed.
    enum Duplex: Sendable, Equatable {
        /// The printer's own.
        case `default`
        case oneSided
        /// Both sides, turned on the long edge.
        case longEdge
        /// Both sides, turned on the short edge.
        case shortEdge
    }

    /// Whether the printer prints colours.
    enum Color: Sendable, Equatable {
        /// The printer's own.
        case `default`
        case color
        case grayscale
    }

    /// The printer's name, or `nil` for the default printer.
    var printerName: String?
    /// The pages, such as `1-3,5`, or `nil` for all of them.
    var pageRanges: String?
    /// The number of copies, from 1.
    var copies: Int32 = 1
    /// Whether the copies are collated, each one whole before the next.
    var collates = true
    /// The orientation of the paper.
    var orientation = Orientation.default
    /// Whether both sides of the paper are printed.
    var duplex = Duplex.default
    /// Whether the printer prints colours.
    var color = Color.default
    /// The width and height of the paper, in inches, in portrait; zero for the printer's own.
    var paperWidth = 0.0
    var paperHeight = 0.0
    /// How much the content is scaled, from 0.1 to 2.
    var scaleFactor = 1.0
    /// Whether the backgrounds of the page are printed.
    var printsBackgrounds = false
    /// Whether the browser prints a header and a footer, with the title, the URL, the date and the page's number.
    var printsHeaderAndFooter = false

    /// Creates the settings of the default printer, with its own settings.
    init() {
    }

    /// Creates settings from the layer's.
    init(_ settings: WLPrintSettings) {
        printerName = String(utf16: settings.printerName)
        pageRanges = String(utf16: settings.pageRanges)
        copies = settings.copies
        collates = settings.collates
        orientation = Orientation(settings.orientation)
        duplex = Duplex(settings.duplex)
        color = Color(settings.color)
        paperWidth = settings.paperWidth
        paperHeight = settings.paperHeight
        scaleFactor = settings.scaleFactor
        printsBackgrounds = settings.printsBackgrounds
        printsHeaderAndFooter = settings.printsHeaderAndFooter
    }

    /// Passes the settings to `body` as the layer takes them.
    func withLayerSettings<Result>(_ body: (UnsafePointer<WLPrintSettings>) -> Result) -> Result {
        let memory = LayerMemory()
        var settings = WLPrintSettings(
            printerName: memory.text(printerName),
            pageRanges: memory.text(pageRanges),
            copies: copies,
            collates: collates,
            orientation: orientation.layerValue,
            duplex: duplex.layerValue,
            color: color.layerValue,
            paperWidth: paperWidth,
            paperHeight: paperHeight,
            scaleFactor: scaleFactor,
            printsBackgrounds: printsBackgrounds,
            printsHeaderAndFooter: printsHeaderAndFooter
        )
        return withExtendedLifetime(memory) {
            body(&settings)
        }
    }
}

// MARK: - PrintSettings + The layer's enumerations

extension PrintSettings.Orientation {
    /// Creates an orientation from the layer's.
    init(_ orientation: WLPrintOrientation) {
        self = switch orientation {
        case .default: .default
        case .portrait: .portrait
        case .landscape: .landscape
        }
    }

    /// The layer's form of the orientation.
    var layerValue: WLPrintOrientation {
        switch self {
        case .default: .default
        case .portrait: .portrait
        case .landscape: .landscape
        }
    }
}

extension PrintSettings.Duplex {
    /// Creates a duplex from the layer's.
    init(_ duplex: WLPrintDuplex) {
        self = switch duplex {
        case .default: .default
        case .oneSided: .oneSided
        case .longEdge: .longEdge
        case .shortEdge: .shortEdge
        }
    }

    /// The layer's form of the duplex.
    var layerValue: WLPrintDuplex {
        switch self {
        case .default: .default
        case .oneSided: .oneSided
        case .longEdge: .longEdge
        case .shortEdge: .shortEdge
        }
    }
}

extension PrintSettings.Color {
    /// Creates a colour from the layer's.
    init(_ color: WLPrintColor) {
        self = switch color {
        case .default: .default
        case .color: .color
        case .grayscale: .grayscale
        }
    }

    /// The layer's form of the colour.
    var layerValue: WLPrintColor {
        switch self {
        case .default: .default
        case .color: .color
        case .grayscale: .grayscale
        }
    }
}
