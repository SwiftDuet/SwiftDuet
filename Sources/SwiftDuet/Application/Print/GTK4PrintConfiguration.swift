import Foundation

// MARK: - GTK4PrintConfiguration

/// The settings of a print dialog on Linux, named after those of GTK 4's `GtkPrintDialog` and `GtkPageSetup`, and of
/// WebKitGTK's settings.
///
/// ``PrintDialog``'s modifiers change these settings for you; change them directly for what only Linux can do:
///
/// ```swift
/// await present(.print(.pdf(data)).gtk { $0.title = "Print the invoice" })
/// ```
public struct GTK4PrintConfiguration: Sendable {
    /// The orientation that the dialog starts with, like `GtkPageSetup`'s, or `nil` for the system's own. The default
    /// is `nil`.
    public var orientation: PrintOrientation?

    /// A Boolean value that indicates whether GTK's print dialog, `GtkPrintDialog`, is shown, which is the desktop's
    /// own where there is one. Without it, the document goes to the default printer with the default settings. The
    /// default is `true`.
    public var showsDialog = true

    /// A Boolean value that indicates whether the backgrounds of a page are printed, like WebKitGTK's
    /// `print-backgrounds`. The default is `true`.
    public var printsBackgrounds = true

    /// The text of the dialog's title bar, like `GtkPrintDialog`'s `title`, or `nil` for the system's own. The default
    /// is `nil`.
    public var title: String?

    /// Creates the default settings.
    public init() {
    }
}
