// MARK: - StandardTexts

/// The texts that SwiftDuet shows by itself: the titles of the standard menu items and menus, and the title and the
/// buttons of the modal dialogs that don't give their own.
///
/// A new value has the platform's texts, in English. To translate them, change those that the application shows, and
/// give the result to ``Desktop/standardTexts`` before ``Desktop/run()``:
///
/// ```swift
/// var texts = StandardTexts()
/// texts.copy = "&Copiar"
/// texts.quit = "Sair do Clicker"
/// texts.editMenu = "&Editar"
/// texts.dialogTitle = "Clicker"
/// texts.cancelButton = "Cancelar"
/// Desktop.shared.standardTexts = texts
/// Desktop.shared.delegate = AppDelegate()
/// Desktop.shared.run()
/// ```
///
/// From then on, ``MenuItem/copy``, ``Menu/edit``, ``MenuBar/standard``,
/// ``ModalDialog/binaryOption(title:message:beforeAnyAction:secondaryTitle:secondaryAction:primaryTitle:primaryAction:)``
/// and the others have the application's texts. A text given to one item, menu or dialog, with
/// ``MenuItem/title(_:)``, ``Menu/title`` or a dialog's parameters, takes the place of these.
///
/// Every platform has the same properties, and ignores those of the items and menus it doesn't have, such as ``hide``
/// on Windows. Their initial values follow each platform's conventions: ``quit`` is “Quit <name>” on macOS, “E&xit” on
/// Windows and “&Quit” on Linux. A text given once is used on every platform; to follow each one's convention, give it
/// with `#if os(…)`.
///
/// In the titles of items and menus, `&` marks the mnemonic, as in ``MenuItem/title``, and macOS leaves it out.
public struct StandardTexts: Sendable, Hashable {
    // MARK: Application menu

    /// The title of ``MenuItem/about``.
    public var about: String

    /// The title of the item made with ``MenuItem/settings(action:)``.
    ///
    /// It's “Settings…” on macOS, or “Preferences…” on macOS 12, as the system named it then; “&Settings…” on Windows;
    /// and “Pr&eferences” on Linux, as GNOME's applications have it.
    public var settings: String

    /// The title of ``MenuItem/services``.
    public var services: String

    /// The title of ``MenuItem/hide``.
    public var hide: String

    /// The title of ``MenuItem/hideOthers``.
    public var hideOthers: String

    /// The title of ``MenuItem/showAll``.
    public var showAll: String

    /// The title of ``MenuItem/quit``: “Quit <name>” on macOS, “E&xit” on Windows and “&Quit” on Linux.
    public var quit: String

    // MARK: Editing

    /// The title of ``MenuItem/undo``.
    public var undo: String

    /// The title of ``MenuItem/redo``.
    public var redo: String

    /// The title of ``MenuItem/cut``.
    public var cut: String

    /// The title of ``MenuItem/copy``.
    public var copy: String

    /// The title of ``MenuItem/paste``.
    public var paste: String

    /// The title of ``MenuItem/delete``.
    public var delete: String

    /// The title of ``MenuItem/selectAll``.
    public var selectAll: String

    // MARK: Windows

    /// The title of ``MenuItem/close``.
    public var close: String

    /// The title of ``MenuItem/minimize``.
    public var minimize: String

    /// The title of ``MenuItem/zoom``.
    public var zoom: String

    /// The title of ``MenuItem/toggleFullScreen``.
    public var toggleFullScreen: String

    /// The title of ``MenuItem/bringAllToFront``.
    public var bringAllToFront: String

    // MARK: Menus

    /// The title of the File menu of ``MenuBar/standard``: “&File”.
    public var fileMenu: String

    /// The title of ``Menu/edit``: “&Edit”.
    public var editMenu: String

    /// The title of ``Menu/window`` and of the menus made with ``Menu/window(_:)``: “&Window”.
    public var windowMenu: String

    /// The title of the menus made with ``Menu/help(_:_:)`` without one of their own: “&Help”.
    public var helpMenu: String

    // MARK: Modal dialogs

    /// The title of the modal dialogs whose own title is empty: “Dialog”.
    ///
    /// It's read when a dialog is presented, so a change reaches the next one. See ``ModalDialogMessage``.
    public var dialogTitle: String

    /// The title of the button of ``ModalDialog/acknowledgement(title:message:okButtonTitle:)``, and of the primary
    /// button of
    /// ``ModalDialog/binaryOption(title:message:beforeAnyAction:secondaryTitle:secondaryAction:primaryTitle:primaryAction:)``,
    /// when they don't give their own: “OK”.
    public var okButton: String

    /// The title of the secondary button of
    /// ``ModalDialog/binaryOption(title:message:beforeAnyAction:secondaryTitle:secondaryAction:primaryTitle:primaryAction:)``,
    /// its cancel action, when it doesn't give its own: “Cancel”.
    public var cancelButton: String

    /// Creates the texts in English, with each platform's conventions.
    ///
    /// The titles of items and menus have their mnemonics, which macOS leaves out. They're the same on every platform
    /// but Settings and Quit: Settings… and Quit <name> on macOS, or Preferences… before macOS 13, as the system named
    /// it then; Settings… and Exit, at the end of the File menu, on Windows; and Preferences and Quit on Linux, as
    /// GNOME's applications have them. The titles that name the application, such as ``about``, have its name, as
    /// ``Menu/application(_:)`` shows it.
    public init() {
        let name = PlatformApplication.name
        about = "&About \(name)"
        #if os(macOS)
            settings = if #available(macOS 13, *) {
                "&Settings…"
            }
            else {
                "&Preferences…"
            }
            quit = "&Quit \(name)"
        #elseif os(Windows)
            settings = "&Settings…"
            quit = "E&xit"
        #else
            settings = "Pr&eferences"
            quit = "&Quit"
        #endif
        services = "&Services"
        hide = "&Hide \(name)"
        hideOthers = "Hide &Others"
        showAll = "Show &All"
        undo = "&Undo"
        redo = "&Redo"
        cut = "Cu&t"
        copy = "&Copy"
        paste = "&Paste"
        delete = "&Delete"
        selectAll = "Select &All"
        close = "&Close"
        minimize = "Mi&nimize"
        zoom = "&Zoom"
        toggleFullScreen = "Enter &Full Screen"
        bringAllToFront = "&Bring All to Front"
        fileMenu = "&File"
        editMenu = "&Edit"
        windowMenu = "&Window"
        helpMenu = "&Help"
        dialogTitle = "Dialog"
        okButton = "OK"
        cancelButton = "Cancel"
    }

    /// The title of a standard item.
    func title(of item: StandardMenuItem) -> String {
        switch item {
        case .about: about
        case .services: services
        case .hide: hide
        case .hideOthers: hideOthers
        case .showAll: showAll
        case .quit: quit
        case .undo: undo
        case .redo: redo
        case .cut: cut
        case .copy: copy
        case .paste: paste
        case .delete: delete
        case .selectAll: selectAll
        case .close: close
        case .minimize: minimize
        case .zoom: zoom
        case .toggleFullScreen: toggleFullScreen
        case .bringAllToFront: bringAllToFront
        }
    }

    /// The texts that SwiftDuet shows, which ``Desktop/standardTexts`` reads and sets.
    ///
    /// They're kept here, rather than in ``Desktop``, so that the standard items, menus and dialogs read them without
    /// creating the shared desktop.
    @MainActor static var inUse = StandardTexts()
}
