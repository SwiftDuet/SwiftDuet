// MARK: - StandardTexts

/// Localisable strings used by SwiftDuet for standard menus, menu items, and default modal dialog chrome.
///
/// Initialised with platform-appropriate English defaults. Customise any strings and assign to
/// ``Desktop/standardTexts`` before calling ``Desktop/run(prewarmsWebView:)``:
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
/// Updates automatically apply to ``MenuItem/copy``, ``Menu/edit``, ``MenuBar/standard``,
/// ``ModalDialog/binaryOption(title:message:beforeAnyAction:secondaryTitle:secondaryAction:primaryTitle:primaryAction:)``,
/// and related factory APIs. Explicit titles passed to ``MenuItem/title(_:)``, ``Menu/title``, or dialog initialisers
/// override these defaults.
///
/// All properties exist across every platform (platform-specific ones such as ``hide`` are ignored where unused).
/// Initial values follow OS conventions (e.g. ``quit`` is "Quit <name>" on macOS, "E&xit" on Windows, and "&Quit" on
/// Linux); wrap assignments in `#if os(…)` if you need platform-specific translations. `&` marks keyboard mnemonics
/// (stripped on macOS).
public struct StandardTexts: Sendable, Hashable {
    // MARK: Application menu

    /// Title of ``MenuItem/about``.
    public var about: String

    /// Title of ``MenuItem/settings(action:)`` (defaults to "Settings…" on macOS 13+, "Preferences…" on macOS 12,
    /// "&Settings…" on Windows, and "Pr&eferences" on Linux).
    public var settings: String

    /// Title of ``MenuItem/services``.
    public var services: String

    /// Title of ``MenuItem/hide``.
    public var hide: String

    /// Title of ``MenuItem/hideOthers``.
    public var hideOthers: String

    /// Title of ``MenuItem/showAll``.
    public var showAll: String

    /// Title of ``MenuItem/quit`` ("Quit <name>" on macOS, "E&xit" on Windows, "&Quit" on Linux).
    public var quit: String

    // MARK: Editing

    /// Title of ``MenuItem/undo``.
    public var undo: String

    /// Title of ``MenuItem/redo``.
    public var redo: String

    /// Title of ``MenuItem/cut``.
    public var cut: String

    /// Title of ``MenuItem/copy``.
    public var copy: String

    /// Title of ``MenuItem/paste``.
    public var paste: String

    /// Title of ``MenuItem/delete``.
    public var delete: String

    /// Title of ``MenuItem/selectAll``.
    public var selectAll: String

    // MARK: Windows

    /// Title of ``MenuItem/close``.
    public var close: String

    /// Title of ``MenuItem/minimize``.
    public var minimize: String

    /// Title of ``MenuItem/zoom``.
    public var zoom: String

    /// Title of ``MenuItem/toggleFullScreen``.
    public var toggleFullScreen: String

    /// Title of ``MenuItem/bringAllToFront``.
    public var bringAllToFront: String

    // MARK: Menus

    /// Title of the File menu in ``MenuBar/standard`` ("&File").
    public var fileMenu: String

    /// Title of ``Menu/edit`` ("&Edit").
    public var editMenu: String

    /// Title of ``Menu/window`` and ``Menu/window(_:)`` ("&Window").
    public var windowMenu: String

    /// Default title of ``Menu/help(_:_:)`` ("&Help").
    public var helpMenu: String

    // MARK: Modal dialogs

    /// Default title for modal dialogs created with an empty title ("Dialog").
    ///
    /// Read whenever a dialog is presented; see ``ModalDialogMessage``.
    public var dialogTitle: String

    /// Default button title for ``ModalDialog/acknowledgement(title:message:okButtonTitle:)`` and the primary button of
    /// ``ModalDialog/binaryOption(title:message:beforeAnyAction:secondaryTitle:secondaryAction:primaryTitle:primaryAction:)``
    /// ("OK").
    public var okButton: String

    /// Default secondary (cancel) button title for
    /// ``ModalDialog/binaryOption(title:message:beforeAnyAction:secondaryTitle:secondaryAction:primaryTitle:primaryAction:)``
    /// ("Cancel").
    public var cancelButton: String

    /// Creates platform-appropriate English defaults.
    ///
    /// Menu titles include `&` mnemonics (omitted on macOS). Application-named items (such as ``about``) embed
    /// ``Menu/application(_:)``'s display name.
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

    /// Active texts backing ``Desktop/standardTexts``, stored here so standard menus and dialogs can read them without
    /// initialising ``Desktop/shared``.
    @MainActor static var inUse = StandardTexts()
}
