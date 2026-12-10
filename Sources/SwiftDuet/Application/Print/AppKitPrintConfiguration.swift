import Foundation

// MARK: - AppKitPrintConfiguration

/// The settings of a print dialog on macOS, named after AppKit's `NSPrintOperation` and `NSPrintInfo`.
///
/// ``PrintDialog``'s modifiers change these settings for you; change them directly for what only macOS can do:
///
/// ```swift
/// await present(.print(.pdf(data)).appKit { $0.pdfScaling = .none })
/// ```
public struct AppKitPrintConfiguration: Sendable {
    /// How a PDF document's pages fit the paper, like PDFKit's `PDFPrintScalingMode`.
    public enum PDFScaling: Sendable, Hashable {
        /// The pages keep their size, and may be cut off.
        case none

        /// The pages are scaled up or down to fill the paper.
        case toFit

        /// Pages larger than the paper are scaled down to fit it; smaller ones keep their size.
        case downToFit
    }

    /// The name of the print job, like `NSPrintOperation`'s `jobTitle`, or `nil` for the system's own, the title of the
    /// window. The default is `nil`.
    public var jobTitle: String?

    /// The orientation of the paper, like `NSPrintInfo`'s `orientation`, or `nil` for the system's own. The default is
    /// `nil`.
    public var orientation: PrintOrientation?

    /// A Boolean value that indicates whether the print panel is shown, like `NSPrintOperation`'s `showsPrintPanel`.
    /// Without it, the document goes to the default printer with the default settings. The default is `true`.
    public var showsPrintPanel = true

    /// A Boolean value that indicates whether a panel shows the progress while the document is printed, like
    /// `NSPrintOperation`'s `showsProgressPanel`. The default is `true`.
    public var showsProgressPanel = true

    /// A Boolean value that indicates whether the backgrounds of a page are printed, like `WKPreferences`'s
    /// `shouldPrintBackgrounds`. The default is `true`.
    ///
    /// The versions of macOS before 13.3 have no such setting, so there it's ignored, and a page's backgrounds are left
    /// out, unless its style asks for them with `print-color-adjust: exact`.
    public var printsBackgrounds = true

    /// How a PDF document's pages fit the paper. The default is ``PDFScaling/downToFit``.
    public var pdfScaling = PDFScaling.downToFit

    /// A Boolean value that indicates whether a PDF document's pages turn to fit the paper's orientation, like PDFKit's
    /// `autoRotate`. The default is `true`.
    public var rotatesPDFPages = true

    /// Creates the default settings.
    public init() {
    }
}
