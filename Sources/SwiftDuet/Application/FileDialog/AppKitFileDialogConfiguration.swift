import Foundation

// MARK: - AppKitFileDialogConfiguration

/// The settings of a file dialog on macOS, named after AppKit's.
///
/// The settings mirror the properties of AppKit's `NSOpenPanel` and `NSSavePanel` with SwiftDuet's own types, so that a
/// dialog compiles on every platform. ``FileDialog``'s presets and modifiers change these settings for you; change them
/// directly for what only macOS can do:
///
/// ```swift
/// let url = await present(.openFile.appKit { $0.showsHiddenFiles = true })
/// ```
///
/// What the dialog answers, one URL or several, is decided by the preset, so there's no setting for it.
public struct AppKitFileDialogConfiguration: Sendable {
    // MARK: Every dialog

    /// The text shown at the top of the dialog, like AppKit's `message`, or `nil` for none. The default is `nil`.
    ///
    /// AppKit's open and save panels don't show their titles, so ``FileDialog/title(_:)`` sets the message.
    public var message: String?

    /// The label of the button that confirms the choice, like AppKit's `prompt`, or `nil` for the system's own, such as
    /// Open or Save. The default is `nil`.
    public var prompt: String?

    /// The file URL of the directory shown first, like AppKit's `directoryURL`, or `nil` to let the system choose,
    /// usually the last one the user saw. The default is `nil`.
    ///
    /// A URL that isn't a file URL is a programming error; in release builds, it's ignored.
    public var directoryURL: URL?

    /// A name under which the system remembers the dialog's state, such as its last directory, like AppKit's
    /// `identifier`, or `nil` to share the application's. The default is `nil`.
    ///
    /// Use it to keep the last directory of one purpose, such as exporting, apart from that of another.
    public var identifier: String?

    /// The types of file the user can open, or save the file as, like AppKit's `allowedContentTypes`. The default is
    /// empty, for any type.
    ///
    /// Dialogs that choose only directories ignore it.
    public var allowedContentTypes: [FileType] = []

    /// A Boolean value that indicates whether the dialog has a button to create a directory. The default is `false`;
    /// the presets that choose directories or save a file set it to `true`.
    public var canCreateDirectories = false

    /// A Boolean value that indicates whether the dialog shows files that are normally hidden. The default is `false`.
    public var showsHiddenFiles = false

    /// A Boolean value that indicates whether the user can enter packages, such as applications, as if they were
    /// directories. The default is `false`.
    public var treatsFilePackagesAsDirectories = false

    // MARK: Dialogs that open

    /// A Boolean value that indicates whether the user can choose files. The presets set it.
    ///
    /// macOS can let the user choose files and directories in one dialog, with this setting and
    /// ``canChooseDirectories`` both set to `true`.
    public var canChooseFiles = true

    /// A Boolean value that indicates whether the user can choose directories. The presets set it.
    public var canChooseDirectories = false

    /// A Boolean value that indicates whether choosing an alias gives the file it points to. The default is `true`.
    public var resolvesAliases = true

    // MARK: Dialogs that save

    /// The name that the file field starts with, like AppKit's `nameFieldStringValue`. The default is empty, for the
    /// system's own, such as Untitled.
    public var nameFieldStringValue = ""

    /// The label of the file field, like AppKit's `nameFieldLabel`, or `nil` for the system's own, such as Save As. The
    /// default is `nil`.
    public var nameFieldLabel: String?

    /// A Boolean value that indicates whether the user can save the file with an extension that isn't in
    /// ``allowedContentTypes``, after confirming it. The default is `false`.
    public var allowsOtherFileTypes = false

    /// A Boolean value that indicates whether the dialog lists ``allowedContentTypes``, for the user to choose one. The
    /// default is `false`; ``FileDialog/types(_:)`` sets it to `true` when there are several types.
    ///
    /// The list is shown on macOS 15 and later. On earlier versions, the user chooses a type by writing its extension.
    public var showsContentTypes = false

    /// Creates the settings of a dialog that opens a file.
    public init() {
    }
}
