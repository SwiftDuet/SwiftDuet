import Foundation

// MARK: - AppKitPrintConfiguration

/// macOS configuration options for a print dialog, mirroring AppKit's `NSPrintOperation` and `NSPrintInfo`.
///
/// ``PrintDialog`` modifiers populate these properties automatically; customise them directly for macOS-only options:
///
/// ```swift
/// await present(.print(.pdf(data)).appKit { $0.pdfScaling = .none })
/// ```
public struct AppKitPrintConfiguration: Sendable {
    /// Page scaling behaviour when printing PDF documents (matching PDFKit's `PDFPrintScalingMode`).
    public enum PDFScaling: Sendable, Hashable {
        /// Print at actual size without scaling (content larger than the paper clips).
        case none

        /// Scale pages up or down to fill the paper.
        case toFit

        /// Shrink pages larger than the paper while leaving smaller pages unscaled.
        case downToFit
    }

    /// Print job display name shown in the print queue (`NSPrintOperation.jobTitle`), or `nil` for the system default
    /// (default `nil`).
    public var jobTitle: String?

    /// Page orientation (`NSPrintInfo.orientation`), or `nil` for the system default (default `nil`).
    public var orientation: PrintOrientation?

    /// Whether the print panel is presented (`NSPrintOperation.showsPrintPanel`; defaults to `true`). Setting `false`
    /// prints directly to the default printer using default settings.
    public var showsPrintPanel = true

    /// Whether printing progress is shown (`NSPrintOperation.showsProgressPanel`; defaults to `true`).
    public var showsProgressPanel = true

    /// Whether web page CSS backgrounds are printed (`WKPreferences.shouldPrintBackgrounds`; defaults to `true`).
    ///
    /// Ignored on macOS versions prior to 13.3, where backgrounds only print if requested via
    /// `print-color-adjust: exact`.
    public var printsBackgrounds = true

    /// PDF page scaling mode (defaults to ``PDFScaling/downToFit``).
    public var pdfScaling = PDFScaling.downToFit

    /// Whether PDF pages auto-rotate to match the paper orientation (`autoRotate`; defaults to `true`).
    public var rotatesPDFPages = true

    /// Creates default macOS print configuration settings.
    public init() {
    }
}
