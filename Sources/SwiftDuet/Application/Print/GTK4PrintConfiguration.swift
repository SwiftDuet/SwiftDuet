import Foundation

// MARK: - GTK4PrintConfiguration

/// Linux configuration options for a print dialog, mirroring GTK 4's `GtkPrintDialog`, `GtkPageSetup`, and WebKitGTK
/// settings.
///
/// ``PrintDialog`` modifiers populate these properties automatically; customise them directly for Linux-only options:
///
/// ```swift
/// await present(.print(.pdf(data)).gtk { $0.title = "Print the invoice" })
/// ```
public struct GTK4PrintConfiguration: Sendable {
    /// Initial page orientation shown in the dialog (`GtkPageSetup`), or `nil` for the system default (default `nil`).
    public var orientation: PrintOrientation?

    /// Whether `GtkPrintDialog` is shown (default `true`). Setting `false` prints directly to the default printer using
    /// default settings, which fails in a Flatpak, whose sandbox doesn't know the computer's printers.
    public var showsDialog = true

    /// Whether web page CSS backgrounds are printed (`print-backgrounds`; defaults to `true`).
    public var printsBackgrounds = true

    /// Dialog title bar text (`GtkPrintDialog.title`), or `nil` for the system default (default `nil`).
    public var title: String?

    /// Creates default Linux print configuration settings.
    public init() {
    }
}
