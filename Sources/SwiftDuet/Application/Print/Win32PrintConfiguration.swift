import Foundation

// MARK: - Win32PrintConfiguration

/// Windows configuration options for a print dialog, mirroring Win32 `PrintDlgEx` and WebView2
/// `ICoreWebView2PrintSettings`.
///
/// ``PrintDialog`` modifiers populate these properties automatically; customise them directly for Windows-only options:
///
/// ```swift
/// await present(.print(.page(LiteralPage(html: html))).win32 { $0.scaleFactor = 0.9 })
/// ```
public struct Win32PrintConfiguration: Sendable {
    /// Initial page orientation shown in the dialog, or `nil` for the printer default (default `nil`).
    public var orientation: PrintOrientation?

    /// Whether the system `PrintDlgEx` dialog is shown (default `true`). Setting `false` prints directly to the default
    /// printer using default settings.
    public var showsDialog = true

    /// Whether web page CSS backgrounds are printed (`ShouldPrintBackgrounds`; defaults to `true`).
    public var printsBackgrounds = true

    /// Whether WebView2 prints headers and footers containing the title, URL, date, and page numbers
    /// (`ShouldPrintHeaderAndFooter`; defaults to `false`).
    public var printsHeaderAndFooter = false

    /// How much the content is scaled, from 0.1 to 2, like WebView2's `ScaleFactor`. The default is 1. A value outside
    /// that range is a programming error; in release builds, it's clamped to it, and NaN is 1.
    public var scaleFactor = 1.0

    /// Creates default Windows print configuration settings.
    public init() {
    }
}
