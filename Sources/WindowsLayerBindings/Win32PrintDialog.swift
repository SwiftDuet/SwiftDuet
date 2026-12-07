import Foundation
import WindowsLayer

// MARK: - Win32PrintSettings

/// How a page is printed: what the user chose in a print dialog, and what the application asks.
public struct Win32PrintSettings: Sendable, Equatable {
    /// The orientation of the paper.
    public enum Orientation: Sendable, Equatable {
        /// The printer's own.
        case `default`
        case portrait
        case landscape
    }

    /// Whether both sides of the paper are printed.
    public enum Duplex: Sendable, Equatable {
        /// The printer's own.
        case `default`
        case oneSided
        /// Both sides, turned on the long edge.
        case longEdge
        /// Both sides, turned on the short edge.
        case shortEdge
    }

    /// Whether the printer prints colours.
    public enum Color: Sendable, Equatable {
        /// The printer's own.
        case `default`
        case color
        case grayscale
    }

    /// The printer's name, or `nil` for the default printer.
    public var printerName: String?
    /// The pages, such as `1-3,5`, or `nil` for all of them.
    public var pageRanges: String?
    /// The number of copies, from 1.
    public var copies = 1
    /// Whether the copies are collated, each one whole before the next.
    public var collates = true
    /// The orientation of the paper.
    public var orientation = Orientation.default
    /// Whether both sides of the paper are printed.
    public var duplex = Duplex.default
    /// Whether the printer prints colours.
    public var color = Color.default
    /// The size of the paper, in inches, in portrait, or `nil` for the printer's own.
    public var paperSize: CGSize?
    /// How much the content is scaled, from 0.1 to 2.
    public var scaleFactor = 1.0
    /// Whether the backgrounds of the page are printed.
    public var printsBackgrounds = false
    /// Whether the browser prints a header and a footer, with the title, the URL, the date and the page's number.
    public var printsHeaderAndFooter = false

    /// Creates the settings of the default printer, with its own settings.
    public init() {
    }

    /// Creates settings from the layer's.
    init(_ native: WLPrintSettings) {
        printerName = String(utf16: native.printerName)
        pageRanges = String(utf16: native.pageRanges)
        copies = Int(native.copies)
        collates = native.collates
        orientation = switch native.orientation {
        case .default: .default
        case .portrait: .portrait
        case .landscape: .landscape
        }
        duplex = switch native.duplex {
        case .default: .default
        case .oneSided: .oneSided
        case .longEdge: .longEdge
        case .shortEdge: .shortEdge
        }
        color = switch native.color {
        case .default: .default
        case .color: .color
        case .grayscale: .grayscale
        }
        if native.paperWidth > 0, native.paperHeight > 0 {
            paperSize = CGSize(width: native.paperWidth, height: native.paperHeight)
        }
        scaleFactor = native.scaleFactor
        printsBackgrounds = native.printsBackgrounds
        printsHeaderAndFooter = native.printsHeaderAndFooter
    }

    /// Passes the settings to `body` as the layer takes them.
    func withNative<Result>(_ body: (UnsafePointer<WLPrintSettings>) -> Result) -> Result {
        let texts = Texts()
        let nativeDuplex: WLPrintDuplex = switch duplex {
        case .default: .default
        case .oneSided: .oneSided
        case .longEdge: .longEdge
        case .shortEdge: .shortEdge
        }
        let nativeColor: WLPrintColor = switch color {
        case .default: .default
        case .color: .color
        case .grayscale: .grayscale
        }
        var native = WLPrintSettings(
            printerName: texts.add(printerName),
            pageRanges: texts.add(pageRanges),
            copies: Int32(clamping: copies),
            collates: collates,
            orientation: orientation.native,
            duplex: nativeDuplex,
            color: nativeColor,
            paperWidth: paperSize.map { Double($0.width) } ?? 0,
            paperHeight: paperSize.map { Double($0.height) } ?? 0,
            scaleFactor: scaleFactor,
            printsBackgrounds: printsBackgrounds,
            printsHeaderAndFooter: printsHeaderAndFooter
        )
        return withExtendedLifetime(texts) {
            body(&native)
        }
    }
}

private extension Win32PrintSettings.Orientation {
    /// The layer's form of the orientation.
    var native: WLPrintOrientation {
        switch self {
        case .default: .default
        case .portrait: .portrait
        case .landscape: .landscape
        }
    }
}

// MARK: - Win32PrintDialog

/// The system's print dialog, `PrintDlgEx`, in which the user chooses the printer and how to print.
@MainActor
public final class Win32PrintDialog {
    /// The layer's dialog.
    private let pointer: OpaquePointer

    /// Creates a dialog that starts with the default printer, without showing it.
    ///
    /// - Parameter orientation: The orientation that it starts with.
    public init(orientation: Win32PrintSettings.Orientation) {
        pointer = WLPrintDialogCreate(orientation.native)
    }

    isolated deinit {
        WLPrintDialogRelease(pointer)
    }

    /// Shows the dialog over a window, and returns at once.
    ///
    /// - Parameters:
    ///   - owner: The window over which it's shown.
    ///   - completion: The function that receives what the user chose, `nil` if the dialog was dismissed, or the
    /// system's error. The settings scale by 1, and print neither backgrounds nor a header and a footer. It's always
    /// called, once.
    public func show(
        over owner: Win32Window,
        completion: @escaping @MainActor @Sendable (Result<Win32PrintSettings?, WindowsError>) -> Void
    ) {
        let completion = Completion(completion)
        guard let window = owner.pointer else {
            completion.finish(with: .success(nil))
            return
        }
        WLPrintDialogShow(pointer, window, finishPrintDialog, Unmanaged.passRetained(completion).toOpaque())
    }

    /// Dismisses the dialog, as if the user had. If it isn't shown yet, it won't be.
    public func cancel() {
        WLPrintDialogCancel(pointer)
    }
}

/// Receives the answer of a print dialog of the layer's.
private func finishPrintDialog(
    _ context: UnsafeMutableRawPointer,
    _ result: WLResult,
    _ settings: UnsafePointer<WLPrintSettings>?
) {
    let completion = Unmanaged<Completion<Result<Win32PrintSettings?, WindowsError>>>.fromOpaque(context)
        .takeRetainedValue()
    let error = WindowsError(result: result)
    guard result >= 0 || error.isCancelled else {
        completion.finish(with: .failure(error))
        return
    }
    completion.finish(with: .success(settings.map { Win32PrintSettings($0.pointee) }))
}

// MARK: - WebView2Control + Printing

/// How printing a page ended.
public enum Win32PrintStatus: Sendable, Equatable {
    case succeeded
    /// The printer wasn't found, or is offline or in an error.
    case printerUnavailable
    /// It failed, for the reason that the browser's result gives.
    case failed(WindowsError)
}

public extension WebView2Control {
    /// Prints the page, without a dialog.
    ///
    /// - Parameters:
    ///   - settings: How to print it.
    ///   - completion: The function that receives how printing ended. It's always called, once.
    func print(
        _ settings: Win32PrintSettings,
        completion: @escaping @MainActor @Sendable (Win32PrintStatus) -> Void
    ) {
        guard let view = layerView else {
            onMainActor { completion(.failed(WindowsError(result: WindowsError.aborted))) }
            return
        }
        let context = Unmanaged.passRetained(Completion(completion)).toOpaque()
        settings.withNative { WLWebViewPrint(view, $0, finishPrinting, context) }
    }

    /// Prints the page to a PDF file, without a dialog.
    ///
    /// - Parameters:
    ///   - path: The file's path.
    ///   - settings: How to print it. The printer's name, the copies and the duplex don't matter.
    ///   - completion: The function that receives how printing ended. It's always called, once.
    func printToPDF(
        at path: String,
        settings: Win32PrintSettings,
        completion: @escaping @MainActor @Sendable (Win32PrintStatus) -> Void
    ) {
        guard let view = layerView else {
            onMainActor { completion(.failed(WindowsError(result: WindowsError.aborted))) }
            return
        }
        let context = Unmanaged.passRetained(Completion(completion)).toOpaque()
        path.withUTF16Text { path in
            settings.withNative { WLWebViewPrintToPDF(view, path, $0, finishPrinting, context) }
        }
    }
}

/// Receives how printing a page of the layer's ended.
private func finishPrinting(_ context: UnsafeMutableRawPointer, _ result: WLResult, _ status: WLPrintStatus) {
    let completion = Unmanaged<Completion<Win32PrintStatus>>.fromOpaque(context).takeRetainedValue()
    switch status {
    case .succeeded:
        completion.finish(with: .succeeded)
    case .printerUnavailable:
        completion.finish(with: .printerUnavailable)
    case .failed:
        completion.finish(with: .failed(WindowsError(result: result)))
    }
}
