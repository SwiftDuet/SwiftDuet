import Foundation

// MARK: - Win32FileDialogConfiguration

/// The settings of a file dialog on Windows, named after Win32's.
///
/// The settings mirror those of Win32's `IFileDialog` with SwiftDuet's own types, so that a dialog compiles on every
/// platform. ``FileDialog``'s presets and modifiers change these settings for you; change them directly for what only
/// Windows can do:
///
/// ```swift
/// let url = await present(.openFile.win32 { $0.forcesShowHidden = true })
/// ```
///
/// What the dialog answers, one URL or several, is decided by the preset, so there's no setting for it.
public struct Win32FileDialogConfiguration: Sendable {
    // MARK: Every dialog

    /// The text of the dialog's title bar, like `SetTitle`, or `nil` for the system's own, such as Open or Save As. The
    /// default is `nil`.
    public var title: String?

    /// The label of the button that confirms the choice, like `SetOkButtonLabel`, or `nil` for the system's own, such
    /// as Open or Save. The default is `nil`.
    public var okButtonLabel: String?

    /// The file URL of the directory shown first, like `SetFolder`, or `nil` to let the system choose, usually the last
    /// one the user saw. The default is `nil`.
    ///
    /// A URL that isn't a file URL is a programming error; in release builds, it's ignored.
    public var folder: URL?

    /// An identifier under which the system remembers the dialog's state, such as its last directory, like
    /// `SetClientGuid`, or `nil` to share the application's. The default is `nil`.
    ///
    /// Use it to keep the last directory of one purpose, such as exporting, apart from that of another.
    public var clientGUID: UUID?

    /// The types of file the user can open, or save the file as, like `SetFileTypes`. The default is empty, for any
    /// type.
    ///
    /// Dialogs that choose directories ignore it.
    public var fileTypes: [FileType] = []

    /// A Boolean value that indicates whether the dialog shows files that are normally hidden, like
    /// `FOS_FORCESHOWHIDDEN`. The default is `false`, for the user's own preference.
    public var forcesShowHidden = false

    /// A Boolean value that indicates whether choosing a shortcut gives the file it points to, unlike
    /// `FOS_NODEREFERENCELINKS`. The default is `true`.
    public var dereferencesLinks = true

    /// A Boolean value that indicates whether the chosen file is added to the user's recent ones, unlike
    /// `FOS_DONTADDTORECENT`. The default is `true`.
    public var addsToRecent = true

    // MARK: Dialogs that save

    /// The name that the file field starts with, like `SetFileName`. The default is empty.
    public var fileName = ""

    /// The label of the file field, like `SetFileNameLabel`, or `nil` for the system's own. The default is `nil`.
    public var fileNameLabel: String?

    /// A Boolean value that indicates whether the user can save the file only with an extension of ``fileTypes``, like
    /// `FOS_STRICTFILETYPES`. The default is `false`.
    public var isStrictAboutFileTypes = false

    /// Creates the settings of a dialog that opens a file.
    public init() {
    }
}
