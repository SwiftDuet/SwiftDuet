import Foundation

// MARK: - AppKitFileDialogConfiguration

/// macOS configuration options for a file dialog, mirroring AppKit panel properties.
///
/// ``FileDialog`` presets and cross-platform modifiers populate these properties automatically; customise them directly
/// for macOS-only capabilities:
///
/// ```swift
/// let url = await present(.openFile.appKit { $0.showsHiddenFiles = true })
/// ```
///
/// The return cardinality (single URL vs array) is fixed by the preset rather than this configuration.
public struct AppKitFileDialogConfiguration: Sendable {
    // MARK: Every dialog

    /// Explanatory prompt shown above the dialog (matching AppKit's `message`), or `nil` for none (default `nil`).
    ///
    /// Because AppKit open/save panels ignore window titles, ``FileDialog/title(_:)`` assigns this property instead.
    public var message: String?

    /// Confirmation button label (matching AppKit's `prompt`), or `nil` for the system default (Open/Save; default
    /// `nil`).
    public var prompt: String?

    /// Initial directory file URL (matching AppKit's `directoryURL`), or `nil` to use the system's remembered folder
    /// (default `nil`).
    ///
    /// Non-file URLs log a programming error and are ignored in release builds.
    public var directoryURL: URL?

    /// Persistence identifier used by AppKit to remember the dialog's last folder/frame independently across flows, or
    /// `nil` to share the app default (default `nil`).
    public var identifier: String?

    /// Allowed ``FileType`` values for opening or saving (empty by default, allowing any type).
    ///
    /// Ignored by directory-only dialogs.
    public var allowedContentTypes: [FileType] = []

    /// Whether the user can create new directories from the dialog (defaults to `false`; enabled automatically by
    /// directory and save presets).
    public var canCreateDirectories = false

    /// Whether hidden files are displayed (defaults to `false`).
    public var showsHiddenFiles = false

    /// Whether bundles/packages such as `.app` bundles can be browsed as directories (defaults to `false`).
    public var treatsFilePackagesAsDirectories = false

    // MARK: Dialogs that open

    /// Whether files may be selected (configured automatically by presets).
    ///
    /// On macOS, setting both this and ``canChooseDirectories`` to `true` allows choosing either files or directories.
    public var canChooseFiles = true

    /// Whether directories may be selected (configured automatically by presets).
    public var canChooseDirectories = false

    /// Whether Finder aliases resolve to their target file (defaults to `true`).
    public var resolvesAliases = true

    // MARK: Dialogs that save

    /// Initial filename populated in the Save field (empty by default for the system default).
    public var nameFieldStringValue = ""

    /// Label beside the Save filename field, or `nil` for the system default (default `nil`).
    public var nameFieldLabel: String?

    /// Whether the user can save using an extension outside ``allowedContentTypes`` after confirmation (defaults to
    /// `false`).
    public var allowsOtherFileTypes = false

    /// Whether the save dialog displays a format dropdown listing ``allowedContentTypes`` on macOS 15+ (defaults to
    /// `false`; ``FileDialog/types(_:)`` enables this automatically when multiple types are provided).
    ///
    /// On macOS 14 and earlier, users choose formats by typing the extension directly.
    public var showsContentTypes = false

    /// Creates default macOS open-file dialog settings.
    public init() {
    }
}
