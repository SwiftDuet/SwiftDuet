import Foundation

// MARK: - PrintDialog

/// Cross-platform system print dialog configuration and document specification.
///
/// Supply an HTML ``Page`` or PDF document constructed in Swift, refine options with modifiers, and present via
/// ``Window/present(_:)-(PrintDialog)``:
///
/// ```swift
/// @Invocable func printReport() {
///     Task {
///         let html = Data(Report(of: library).html.utf8)
///         await present(.print(.page(LiteralPage(html: html))).jobName("Library report"))
///     }
/// }
/// ```
///
/// | Document | Rendered/printed by |
/// |---|---|
/// | ``PrintDocument/page(_:)`` | Hidden webview loading the page identically to a window |
/// | ``PrintDocument/pdf(_:)`` / ``PrintDocument/pdfFile(_:)`` | PDFKit on macOS; WebView2 on Windows; GTK on Linux |
///
/// Holds separate per-platform configurations (``appKit``, ``win32``, ``gtk``); cross-platform modifiers update all
/// applicable platforms, and platform-specific closures adjust individual platforms:
///
/// ```swift
/// await present(.print(.pdf(invoice)).appKit { $0.pdfScaling = .toFit })
/// ```
///
/// - Note: On macOS, sandboxed apps require the `com.apple.security.print` entitlement.
public struct PrintDialog: Sendable {
    /// Target document to print.
    public let document: PrintDocument

    /// macOS-specific print configuration.
    public var appKit: AppKitPrintConfiguration

    /// Windows-specific print configuration.
    public var win32: Win32PrintConfiguration

    /// Linux/GTK-specific print configuration.
    public var gtk: GTK4PrintConfiguration

    /// Creates a print dialog for `document` with default platform settings.
    private init(_ document: PrintDocument) {
        self.document = document
        appKit = AppKitPrintConfiguration()
        win32 = Win32PrintConfiguration()
        gtk = GTK4PrintConfiguration()
    }

    // MARK: Presets

    /// Creates a print dialog for `document`.
    ///
    /// ```swift
    /// await present(.print(.pdfFile(invoiceURL)))
    /// ```
    ///
    /// - Parameter document: HTML page or PDF document to print.
    /// - Returns: Configured print dialog.
    public static func print(_ document: PrintDocument) -> PrintDialog {
        .init(document)
    }

    // MARK: Modifiers

    /// Returns a copy overriding the print job display name shown in the print queue.
    ///
    /// Sets ``AppKitPrintConfiguration/jobTitle`` on macOS; ignored on Windows and Linux (which derive job titles from
    /// the page `<title>` or PDF filename).
    ///
    /// - Parameter name: Job name, or `nil` for the system default.
    /// - Returns: Updated print dialog copy.
    public func jobName(_ name: String?) -> PrintDialog {
        appKit { $0.jobTitle = name }
    }

    /// Returns a copy setting the initial paper orientation (users can still override this in the dialog; CSS `@page`
    /// rules can also specify orientation).
    ///
    /// - Parameter orientation: Initial orientation, or `nil` for the system default.
    /// - Returns: Updated print dialog copy.
    public func orientation(_ orientation: PrintOrientation?) -> PrintDialog {
        appKit { $0.orientation = orientation }
            .win32 { $0.orientation = orientation }
            .gtk { $0.orientation = orientation }
    }

    /// Returns a copy that shows the dialog, or prints at once to the default printer, with its default settings.
    ///
    /// On macOS, this sets ``AppKitPrintConfiguration/showsPrintPanel``; on Windows,
    /// ``Win32PrintConfiguration/showsDialog``; on Linux, ``GTK4PrintConfiguration/showsDialog``.
    ///
    /// - Parameter shows: `true` to let the user choose the printer and the settings, which is the default; `false` to
    /// print without asking.
    /// - Returns: The changed dialog.
    public func showsDialog(_ shows: Bool) -> PrintDialog {
        appKit { $0.showsPrintPanel = shows }.win32 { $0.showsDialog = shows }.gtk { $0.showsDialog = shows }
    }

    /// Returns a copy controlling whether the system print dialog is displayed (if `false`, prints directly to the
    /// default printer using default settings).
    ///
    /// Sets ``AppKitPrintConfiguration/showsPrintPanel`` on macOS, ``Win32PrintConfiguration/showsDialog`` on Windows,
    /// and ``GTK4PrintConfiguration/showsDialog`` on Linux.
    ///
    /// - Parameter shows: Whether to show the print dialog (`true` by default).
    /// - Returns: Updated print dialog copy.
    public func showsDialog(_ shows: Bool) -> PrintDialog {
        appKit { $0.showsPrintPanel = shows }
            .win32 { $0.showsDialog = shows }
            .gtk { $0.showsDialog = shows }
    }

    /// Returns a copy controlling whether web page CSS backgrounds (colours and images) are printed (PDF documents are
    /// always printed intact).
    ///
    /// - Parameter prints: `true` to print backgrounds (default), or `false` to omit them.
    /// - Returns: Updated print dialog copy.
    public func printsBackgrounds(_ prints: Bool) -> PrintDialog {
        appKit { $0.printsBackgrounds = prints }
            .win32 { $0.printsBackgrounds = prints }
            .gtk { $0.printsBackgrounds = prints }
    }

    /// Returns a copy with macOS-specific print settings modified by `change`.
    ///
    /// ```swift
    /// let dialog = PrintDialog.print(.pdf(data)).appKit { $0.showsProgressPanel = false }
    /// ```
    ///
    /// - Parameter change: Closure mutating the macOS configuration.
    /// - Returns: Updated print dialog copy.
    public func appKit(_ change: (inout AppKitPrintConfiguration) -> Void) -> PrintDialog {
        var dialog = self
        change(&dialog.appKit)
        return dialog
    }

    /// Returns a copy with Windows-specific print settings modified by `change`.
    ///
    /// - Parameter change: Closure mutating the Windows configuration.
    /// - Returns: Updated print dialog copy.
    public func win32(_ change: (inout Win32PrintConfiguration) -> Void) -> PrintDialog {
        var dialog = self
        change(&dialog.win32)
        return dialog
    }

    /// Returns a copy with Linux/GTK-specific print settings modified by `change`.
    ///
    /// - Parameter change: Closure mutating the Linux/GTK configuration.
    /// - Returns: Updated print dialog copy.
    public func gtk(_ change: (inout GTK4PrintConfiguration) -> Void) -> PrintDialog {
        var dialog = self
        change(&dialog.gtk)
        return dialog
    }
}

// MARK: - PrintDocument

/// Printable content provided by Swift: an HTML ``Page`` or a PDF document.
///
/// The page itself never initiates printing directly; pass data from JavaScript via an ``Invocable(_:arguments:)``
/// method (such as `Data` decoded from Base64):
///
/// ```swift
/// @Invocable func printPDF(_ pdf: Data) {
///     Task {
///         await present(.print(.pdf(pdf)))
///     }
/// }
/// ```
public enum PrintDocument: Sendable, Hashable {
    /// Web page rendered and printed via a hidden webview.
    ///
    /// Served using the window's ``Window/contentSecurityPolicy`` so sibling assets resolve normally, without `be.js`
    /// or the bridge and with external navigation disabled. Printed after its `load` event fires; use `@page` CSS rules
    /// for paper dimensions/margins and `@media print` for print-only styling.
    case page(any Page)

    /// In-memory PDF document bytes.
    case pdf(Data)

    /// Local file URL to a PDF document (non-file URLs log a programming error and fail printing in release builds).
    case pdfFile(URL)

    /// Returns whether two print documents are equal (pages match when both hold equal instances of the same ``Page``
    /// type).
    public static func == (lhs: PrintDocument, rhs: PrintDocument) -> Bool {
        switch (lhs, rhs) {
        case let (.page(left), .page(right)):
            AnyHashable(left) == AnyHashable(right)
        case let (.pdf(left), .pdf(right)):
            left == right
        case let (.pdfFile(left), .pdfFile(right)):
            left == right
        default:
            false
        }
    }

    /// Hashes the document case and payload.
    public func hash(into hasher: inout Hasher) {
        switch self {
        case let .page(page):
            hasher.combine(0)
            hasher.combine(AnyHashable(page))
        case let .pdf(data):
            hasher.combine(1)
            hasher.combine(data)
        case let .pdfFile(url):
            hasher.combine(2)
            hasher.combine(url)
        }
    }
}

// MARK: - PrintOutcome

/// Result of presenting a ``PrintDialog``.
public enum PrintOutcome: Sendable, Hashable {
    /// Sent to the printer or saved to the user's chosen destination (such as a PDF file).
    case printed

    /// User cancelled, dialog was dismissed, or dialog was suppressed because another dialog was open.
    case cancelled

    /// Document could not be loaded or printed (details are logged).
    case failed
}

// MARK: - PrintOrientation

/// Page print orientation.
public enum PrintOrientation: Sendable, Hashable {
    /// Vertical orientation (taller than wide).
    case portrait

    /// Horizontal orientation (wider than tall).
    case landscape
}
