import Foundation
import WindowsLayer

// MARK: - NativePrintDialog

/// Native Windows implementation of ``PrintDialog``: displays the system `PrintDlgEx` dialog over the owner window and
/// prints the document via a hidden ``PrintWebView2`` using the chosen settings.
///
/// The document begins loading in the background as soon as the dialog opens so it is ready (or nearly ready) by the
/// time the user confirms printing.
@MainActor
final class NativePrintDialog: PlatformPrintDialog {
    /// Print dialog configuration and document to print.
    let dialog: PrintDialog
    /// Owning window requesting the print job.
    private weak var owner: Window?
    /// Owning window class name for log messages.
    private let ownerName: String
    /// Underlying `WLPrintDialog` pointer while the system dialog is open.
    private var layerDialog: OpaquePointer?
    /// Hidden WebView2 instance loading the document to print.
    private var webView: PrintWebView2?
    /// Whether the document finished loading successfully (`nil` while loading).
    private var isLoaded: Bool?
    /// Resolved print settings (from the dialog or silent defaults), once available.
    private var chosen: PrintSettings?
    /// Whether printing has started on `webView`.
    private var isPrinting = false
    /// Completion callback for `run(on:completion:)`, cleared once invoked.
    private var completion: (@MainActor (PrintOutcome) -> Void)?

    /// Creates a print coordinator for `dialog` on `owner` without showing the dialog yet.
    init(_ dialog: PrintDialog, owner: Window) {
        self.dialog = dialog
        self.owner = owner
        ownerName = String(describing: type(of: owner))
    }

    isolated deinit {
        releaseLayerDialog()
    }

    /// Application-specified print settings merged into the user's dialog selection (orientation, background printing,
    /// headers/footers, and scale factor clamped to WebView2's `[0.1, 2.0]` range).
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

    /// Begins loading the document and presents the system print dialog over `window` (unless `showsDialog` is
    /// `false`).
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

    /// Starts printing once both print settings and document loading have completed.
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

    /// Programmatically cancels the print dialog (or prevents it from appearing if not yet shown).
    func cancel() {
        guard completion != nil else {
            return
        }
        if let layerDialog {
            WLPrintDialogCancel(layerDialog)
        }
        end(with: .cancelled)
    }

    /// Tears down the hidden print webview and invokes `completion` once with `outcome`.
    private func end(with outcome: PrintOutcome) {
        let completion = completion
        self.completion = nil
        webView?.tearDown()
        webView = nil
        completion?(outcome)
    }

    /// Releases `layerDialog` (destruction completes once the system dialog finishes closing).
    private func releaseLayerDialog() {
        if let layerDialog {
            self.layerDialog = nil
            WLPrintDialogRelease(layerDialog)
        }
    }
}

/// C callback completing `WLPrintDialogShow` with the chosen settings, cancellation, or error.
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

/// Swift representation of `WLPrintSettings` passed between the windows thread and the main actor.
struct PrintSettings: Sendable, Equatable {
    /// Page orientation.
    enum Orientation: Sendable, Equatable {
        /// Printer's default orientation.
        case `default`
        case portrait
        case landscape
    }

    /// Duplex (double-sided) printing mode.
    enum Duplex: Sendable, Equatable {
        /// Printer's default duplex mode.
        case `default`
        case oneSided
        /// Double-sided, flipping along the long edge.
        case longEdge
        /// Double-sided, flipping along the short edge.
        case shortEdge
    }

    /// Colour mode.
    enum Color: Sendable, Equatable {
        /// Printer's default colour mode.
        case `default`
        case color
        case grayscale
    }

    /// Target printer name, or `nil` for the default printer.
    var printerName: String?
    /// Page range expression (e.g. `1-3,5`), or `nil` for all pages.
    var pageRanges: String?
    /// Number of copies (1 or greater).
    var copies: Int32 = 1
    /// Whether multi-copy prints are collated.
    var collates = true
    /// Page orientation.
    var orientation = Orientation.default
    /// Duplex mode.
    var duplex = Duplex.default
    /// Colour mode.
    var color = Color.default
    /// Paper dimensions in inches (portrait orientation), or `0` for the printer's default.
    var paperWidth = 0.0
    var paperHeight = 0.0
    /// Content scale factor (`0.1` to `2.0`).
    var scaleFactor = 1.0
    /// Whether CSS backgrounds are printed.
    var printsBackgrounds = false
    /// Whether the browser adds headers and footers (title, URL, date, page number).
    var printsHeaderAndFooter = false

    /// Creates default print settings.
    init() {
    }

    /// Converts from a `WLPrintSettings` struct.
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

    /// Builds temporary `WLPrintSettings` and passes them to `body`.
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

// MARK: - PrintSettings + WindowsLayer conversions

extension PrintSettings.Orientation {
    /// Converts from a `WLPrintOrientation`.
    init(_ orientation: WLPrintOrientation) {
        self = switch orientation {
        case .default: .default
        case .portrait: .portrait
        case .landscape: .landscape
        }
    }

    /// Equivalent `WLPrintOrientation`.
    var layerValue: WLPrintOrientation {
        switch self {
        case .default: .default
        case .portrait: .portrait
        case .landscape: .landscape
        }
    }
}

extension PrintSettings.Duplex {
    /// Converts from a `WLPrintDuplex`.
    init(_ duplex: WLPrintDuplex) {
        self = switch duplex {
        case .default: .default
        case .oneSided: .oneSided
        case .longEdge: .longEdge
        case .shortEdge: .shortEdge
        }
    }

    /// Equivalent `WLPrintDuplex`.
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
    /// Converts from a `WLPrintColor`.
    init(_ color: WLPrintColor) {
        self = switch color {
        case .default: .default
        case .color: .color
        case .grayscale: .grayscale
        }
    }

    /// Equivalent `WLPrintColor`.
    var layerValue: WLPrintColor {
        switch self {
        case .default: .default
        case .color: .color
        case .grayscale: .grayscale
        }
    }
}
