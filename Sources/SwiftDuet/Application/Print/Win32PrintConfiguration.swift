import Foundation

// MARK: - Win32PrintConfiguration

/// The settings of a print dialog on Windows, named after those of Win32's `PrintDlgEx` and WebView2's
/// `ICoreWebView2PrintSettings`.
///
/// ``PrintDialog``'s modifiers change these settings for you; change them directly for what only Windows can do:
///
/// ```swift
/// await present(.print(.page(LiteralPage(html: html))).win32 { $0.scaleFactor = 0.9 })
/// ```
public struct Win32PrintConfiguration: Sendable {
    /// The orientation that the dialog starts with, or `nil` for the printer's own. The default is `nil`.
    public var orientation: PrintOrientation?

    /// A Boolean value that indicates whether the system's print dialog, `PrintDlgEx`, is shown. Without it, the
    /// document goes to the default printer with the default settings. The default is `true`.
    public var showsDialog = true

    /// A Boolean value that indicates whether the backgrounds of a page are printed, like WebView2's
    /// `ShouldPrintBackgrounds`. The default is `true`.
    public var printsBackgrounds = true

    /// A Boolean value that indicates whether WebView2 prints a header and a footer, with the page's title, its URL,
    /// the date and the page's number, like `ShouldPrintHeaderAndFooter`. The default is `false`.
    public var printsHeaderAndFooter = false

    /// How much the content is scaled, from 0.1 to 2, like WebView2's `ScaleFactor`. The default is 1. A value outside
    /// that range is a programming error; in release builds, it's clamped to it, and NaN is 1.
    public var scaleFactor = 1.0

    /// Creates the default settings.
    public init() {
    }
}
