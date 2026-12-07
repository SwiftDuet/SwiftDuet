import Foundation

// MARK: - GTK4FileDialogConfiguration

/// The settings of a file dialog on Linux, named after GTK 4's.
///
/// The settings mirror the properties of GTK 4's `GtkFileDialog`, which uses the desktop's own dialog, through its
/// portal, where there is one. ``FileDialog``'s presets and modifiers change these settings for you; change them
/// directly for what only Linux can do:
///
/// ```swift
/// let url = await present(.openFile.gtk { $0.isModal = false })
/// ```
///
/// What the dialog answers, one URL or several, is decided by the preset, so there's no setting for it.
public struct GTK4FileDialogConfiguration: Sendable {
    // MARK: Every dialog

    /// The text of the dialog's title bar, like `GtkFileDialog`'s `title`, or `nil` for the system's own, such as Open
    /// or Save. The default is `nil`.
    public var title: String?

    /// The label of the button that confirms the choice, like `accept-label`, or `nil` for the system's own, such as
    /// Open or Save. The default is `nil`.
    public var acceptLabel: String?

    /// The file URL of the directory shown first, like `initial-folder`, or `nil` to let the system choose. The default
    /// is `nil`.
    ///
    /// A URL that isn't a file URL is a programming error; in release builds, it's ignored.
    public var initialFolder: URL?

    /// The types of file the user can open, or save the file as, like `filters`. The default is empty, for any type.
    ///
    /// Each type is a filter that the user can choose, of the names that end with one of its extensions. Dialogs that
    /// choose directories ignore it.
    public var filters: [FileType] = []

    /// A Boolean value that indicates whether the dialog blocks the window it's shown over, like `modal`. The default
    /// is `true`.
    public var isModal = true

    // MARK: Dialogs that save

    /// The name that the file field starts with, like `initial-name`. The default is empty.
    public var initialName = ""

    /// Creates the settings of a dialog that opens a file.
    public init() {
    }
}
