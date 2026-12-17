import Foundation

// MARK: - GTK4FileDialogConfiguration

/// Linux configuration options for a file dialog, mirroring GTK 4's `GtkFileDialog` (which delegates to the desktop
/// portal when available).
///
/// ``FileDialog`` presets and modifiers populate these properties automatically; customise them directly for
/// Linux-specific options:
///
/// ```swift
/// let url = await present(.openFile.gtk { $0.isModal = false })
/// ```
///
/// The return cardinality (single URL vs array) is fixed by the preset rather than this configuration.
public struct GTK4FileDialogConfiguration: Sendable {
    // MARK: Every dialog

    /// Dialog title bar text (`title`), or `nil` for the system default (default `nil`).
    public var title: String?

    /// Confirmation button label (`accept-label`), or `nil` for the system default (default `nil`).
    public var acceptLabel: String?

    /// Initial directory file URL (`initial-folder`), or `nil` for the system default (default `nil`).
    ///
    /// Non-file URLs log a programming error and are ignored in release builds.
    public var initialFolder: URL?

    /// File type filters (`filters`) offered in the chooser (empty by default, allowing any type). Ignored when
    /// choosing directories.
    public var filters: [FileType] = []

    /// Whether the dialog is modal to its parent window (`modal`; defaults to `true`).
    public var isModal = true

    // MARK: Dialogs that save

    /// Initial filename populated in the Save field (`initial-name`; empty by default).
    public var initialName = ""

    /// Creates default GTK 4 open-file dialog settings.
    public init() {
    }
}
