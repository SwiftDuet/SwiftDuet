import Foundation

// MARK: - Win32FileDialogConfiguration

/// Windows configuration options for a file dialog, mirroring Win32 `IFileDialog`.
///
/// ``FileDialog`` presets and modifiers populate these properties automatically; customise them directly for
/// Windows-only options:
///
/// ```swift
/// let url = await present(.openFile.win32 { $0.forcesShowHidden = true })
/// ```
///
/// The return cardinality (single URL vs array) is fixed by the preset rather than this configuration.
public struct Win32FileDialogConfiguration: Sendable {
    // MARK: Every dialog

    /// Dialog title bar text (`SetTitle`), or `nil` for the system default (default `nil`).
    public var title: String?

    /// Confirmation button label (`SetOkButtonLabel`), or `nil` for the system default (default `nil`).
    public var okButtonLabel: String?

    /// Initial directory file URL (`SetFolder`), or `nil` to use the system's remembered folder (default `nil`).
    ///
    /// Non-file URLs log a programming error and are ignored in release builds.
    public var folder: URL?

    /// Persistence GUID (`SetClientGuid`) identifying this dialog so Windows remembers its folder separately per flow,
    /// or
    /// `nil` to share the app default (default `nil`).
    public var clientGUID: UUID?

    /// Allowed file types (`SetFileTypes`) for opening or saving (empty by default, allowing any type). Ignored by
    /// directory-only dialogs.
    public var fileTypes: [FileType] = []

    /// Whether hidden files are displayed (`FOS_FORCESHOWHIDDEN`; defaults to `false`, following the user's Explorer
    /// setting).
    public var forcesShowHidden = false

    /// Whether `.lnk` shortcuts resolve to their target file (inverse of `FOS_NODEREFERENCELINKS`; defaults to `true`).
    public var dereferencesLinks = true

    /// Whether the chosen file is added to Windows's Recent Items list (inverse of `FOS_DONTADDTORECENT`; defaults to
    /// `true`).
    public var addsToRecent = true

    // MARK: Dialogs that save

    /// Initial filename populated in the Save field (`SetFileName`; empty by default).
    public var fileName = ""

    /// Label beside the Save filename field (`SetFileNameLabel`), or `nil` for the system default (default `nil`).
    public var fileNameLabel: String?

    /// Whether the user must save with one of the extensions in ``fileTypes`` (`FOS_STRICTFILETYPES`; defaults to
    /// `false`).
    public var isStrictAboutFileTypes = false

    /// Creates default Win32 open-file dialog settings.
    public init() {
    }
}
