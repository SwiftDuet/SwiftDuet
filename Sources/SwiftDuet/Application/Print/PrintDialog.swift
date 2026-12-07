import Foundation

// MARK: - PrintDialog

/// The system's print dialog, with the document it prints, described separately for each platform.
///
/// The document is made by Swift: from the application's model, downloaded, or received from the page through an
/// ``Invocable(_:arguments:)`` method. Start from ``print(_:)``, refine the dialog with modifiers, and show it with
/// ``Window/present(_:)-(PrintDialog)``, which waits until the document is printed or the user cancels:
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
/// A document can be HTML, as any ``Page``, or PDF:
///
/// | Document | Printed by |
/// |---|---|
/// | ``PrintDocument/page(_:)`` | a hidden webview, which loads the page as a window would |
/// | ``PrintDocument/pdf(_:)`` and ``PrintDocument/pdfFile(_:)`` | PDFKit on macOS; WebView2 on Windows |
///
/// Like a ``FileDialog``, a print dialog holds one set of settings per platform, named after that platform's own API:
/// ``appKit`` for macOS, ``win32`` for Windows and ``gtk`` for Linux. Only the settings of the platform the application
/// runs on are used. Each modifier returns a changed copy, and changes the settings of every platform that can do what
/// it asks. To change a setting that only one platform has, use the modifier named after that platform:
///
/// ```swift
/// await present(.print(.pdf(invoice)).appKit { $0.pdfScaling = .toFit })
/// ```
///
/// - Note: On macOS, an application in the App Sandbox needs the entitlement `com.apple.security.print`.
public struct PrintDialog: Sendable {
    /// The document to print.
    public let document: PrintDocument

    /// The settings used on macOS.
    public var appKit: AppKitPrintConfiguration

    /// The settings used on Windows.
    public var win32: Win32PrintConfiguration

    /// The settings used on Linux.
    public var gtk: GTK4PrintConfiguration

    /// Creates a dialog that prints `document`, with each platform's default settings.
    private init(_ document: PrintDocument) {
        self.document = document
        appKit = AppKitPrintConfiguration()
        win32 = Win32PrintConfiguration()
        gtk = GTK4PrintConfiguration()
    }

    // MARK: Presets

    /// A dialog that prints the given document.
    ///
    /// ```swift
    /// await present(.print(.pdfFile(invoiceURL)))
    /// ```
    ///
    /// - Parameter document: The document to print.
    /// - Returns: The dialog.
    public static func print(_ document: PrintDocument) -> PrintDialog {
        .init(document)
    }

    // MARK: Modifiers

    /// Returns a copy with the given name for the print job, which the system shows in the printer's queue.
    ///
    /// On macOS, this sets ``AppKitPrintConfiguration/jobTitle``. On Windows and Linux, the job is named after the
    /// page's `<title>`, or the PDF document's file, so this modifier changes nothing there.
    ///
    /// - Parameter name: The name, or `nil` for the system's own, usually the title of the page or of the window.
    /// - Returns: The changed dialog.
    public func jobName(_ name: String?) -> PrintDialog {
        appKit { $0.jobTitle = name }
    }

    /// Returns a copy that prints in the given orientation, which the user can still change in the dialog.
    ///
    /// On macOS, this sets ``AppKitPrintConfiguration/orientation``; on Windows,
    /// ``Win32PrintConfiguration/orientation``; on Linux, ``GTK4PrintConfiguration/orientation``.
    /// A page's CSS can choose its own with `@page { size: landscape }`.
    ///
    /// - Parameter orientation: The orientation, or `nil` for the system's own, usually the last one used.
    /// - Returns: The changed dialog.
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

    /// Returns a copy that prints the backgrounds of a page, its colours and images, or leaves them out.
    ///
    /// On macOS, this sets ``AppKitPrintConfiguration/printsBackgrounds``; on Windows,
    /// ``Win32PrintConfiguration/printsBackgrounds``; on Linux, ``GTK4PrintConfiguration/printsBackgrounds``. A PDF
    /// document is always printed whole.
    ///
    /// - Parameter prints: `true` to print them, which is the default; `false` to leave them out, as browsers do.
    /// - Returns: The changed dialog.
    public func printsBackgrounds(_ prints: Bool) -> PrintDialog {
        appKit { $0.printsBackgrounds = prints }
            .win32 { $0.printsBackgrounds = prints }
            .gtk { $0.printsBackgrounds = prints }
    }

    /// Returns a copy with the settings used on macOS changed by the given closure.
    ///
    /// Use this modifier for settings that only macOS has:
    ///
    /// ```swift
    /// let dialog = PrintDialog.print(.pdf(data)).appKit { $0.showsProgressPanel = false }
    /// ```
    ///
    /// - Parameter change: A closure that changes the settings it receives.
    /// - Returns: The changed dialog.
    public func appKit(_ change: (inout AppKitPrintConfiguration) -> Void) -> PrintDialog {
        var dialog = self
        change(&dialog.appKit)
        return dialog
    }

    /// Returns a copy with the settings used on Windows changed by the given closure.
    ///
    /// - Parameter change: A closure that changes the settings it receives.
    /// - Returns: The changed dialog.
    public func win32(_ change: (inout Win32PrintConfiguration) -> Void) -> PrintDialog {
        var dialog = self
        change(&dialog.win32)
        return dialog
    }

    /// Returns a copy with the settings used on Linux changed by the given closure.
    ///
    /// - Parameter change: A closure that changes the settings it receives.
    /// - Returns: The changed dialog.
    public func gtk(_ change: (inout GTK4PrintConfiguration) -> Void) -> PrintDialog {
        var dialog = self
        change(&dialog.gtk)
        return dialog
    }
}

// MARK: - PrintDocument

/// A document to print: a web page, or a PDF document.
///
/// The application makes the document; the page never chooses what is printed. To print something that the page makes,
/// such as a PDF document from a JavaScript library, the page sends it to an ``Invocable(_:arguments:)`` method, which
/// receives `Data` as a string in Base64:
///
/// ```swift
/// @Invocable func printPDF(_ pdf: Data) {
///     Task {
///         await present(.print(.pdf(pdf)))
///     }
/// }
/// ```
public enum PrintDocument: Sendable, Hashable {
    /// A web page, printed by a hidden webview.
    ///
    /// The page is served as a window's would be, with the window's ``Window/contentSecurityPolicy``, so a
    /// ``LocalPage`` can use the images and style sheets beside it. It has neither `be` nor the bridge, and it can't go
    /// to another page. It's printed when it finishes loading, after its `load` event, so what its scripts draw must be
    /// drawn by then. Its CSS decides how it's printed: `@page` for the size and the margins of the paper, and `@media
    /// print` for what only the paper shows.
    case page(any Page)

    /// The bytes of a PDF document.
    case pdf(Data)

    /// The file URL of a PDF document.
    ///
    /// A URL that isn't a file URL is a programming error; in release builds, the document isn't printed.
    case pdfFile(URL)

    /// Returns a Boolean value that indicates whether two documents are the same.
    ///
    /// Documents of different kinds are never equal. Pages are equal when they're of the same type and equal.
    ///
    /// - Parameters:
    ///   - lhs: A document.
    ///   - rhs: Another document.
    /// - Returns: `true` if the documents are the same.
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

    /// Hashes the document's kind and content into the given hasher.
    ///
    /// - Parameter hasher: The hasher to use.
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

/// How printing ended.
public enum PrintOutcome: Sendable, Hashable {
    /// The document went to the printer, or to the destination that the user chose, such as a PDF file.
    case printed

    /// The user cancelled, the dialog was dismissed, or it wasn't shown, because another was.
    case cancelled

    /// The document couldn't be printed: it couldn't be read or loaded, or the printer failed. The reason is in the
    /// log.
    case failed
}

// MARK: - PrintOrientation

/// The orientation of the paper.
public enum PrintOrientation: Sendable, Hashable {
    /// Taller than it's wide.
    case portrait

    /// Wider than it's tall.
    case landscape
}
