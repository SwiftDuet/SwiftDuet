import CGTK

// MARK: - StandardMenuItem + GTK

/// What the platform-neutral core reads about the standard menu items, taken from the conventions of GNOME and GTK.
extension StandardMenuItem {
    /// Whether Linux has the item: those of editing, Close and Quit. The others are macOS's.
    var platformIsAvailable: Bool {
        switch self {
        case .quit, .undo, .redo, .cut, .copy, .paste, .delete, .selectAll, .close: true
        case .about, .services, .hide, .hideOthers, .showAll, .minimize, .zoom, .toggleFullScreen, .bringAllToFront:
            false
        }
    }

    /// The item's title on Linux, with its mnemonic.
    var platformTitle: String {
        switch self {
        case .about: "&About \(PlatformApplication.name)"
        case .services: "&Services"
        case .hide: "&Hide \(PlatformApplication.name)"
        case .hideOthers: "Hide &Others"
        case .showAll: "Show &All"
        case .quit: "&Quit"
        case .undo: "&Undo"
        case .redo: "&Redo"
        case .cut: "Cu&t"
        case .copy: "&Copy"
        case .paste: "&Paste"
        case .delete: "&Delete"
        case .selectAll: "Select &All"
        case .close: "&Close"
        case .minimize: "Mi&nimize"
        case .zoom: "&Maximize"
        case .toggleFullScreen: "&Full Screen"
        case .bringAllToFront: "&Bring All to Front"
        }
    }

    /// The item's shortcut on Linux, or `nil` for none, as GNOME's applications have them.
    var platformShortcut: KeyboardShortcut? {
        switch self {
        case .quit: "q"
        case .undo: "z"
        case .redo: KeyboardShortcut("z", modifiers: [.command, .shift])
        case .cut: "x"
        case .copy: "c"
        case .paste: "v"
        case .delete: KeyboardShortcut(.delete, modifiers: [])
        case .selectAll: "a"
        case .close: "w"
        case .about, .services, .hide, .hideOthers, .showAll, .minimize, .zoom, .toggleFullScreen, .bringAllToFront:
            nil
        }
    }

    /// The editing command with which WebKit does an editing item, or `nil` for the others.
    var editCommand: String? {
        switch self {
        case .undo: "Undo"
        case .redo: "Redo"
        case .cut: "Cut"
        case .copy: "Copy"
        case .paste: "Paste"
        case .delete: "Delete"
        case .selectAll: "SelectAll"
        default: nil
        }
    }
}

// MARK: - MenuItem + GTK

extension MenuItem {
    /// The title of the Settings item on Linux, with its mnemonic: Preferences, as GNOME's applications have it.
    static var platformSettingsTitle: String {
        "Pr&eferences"
    }

    /// The shortcut of the Settings item on Linux, Ctrl+, as in GNOME's applications.
    static var platformSettingsShortcut: KeyboardShortcut? {
        ","
    }
}

// MARK: - Menu.Role + GTK

extension Menu.Role {
    /// Whether Linux shows a menu with this role: the application menu and the Window menu are macOS's.
    var platformIsShown: Bool {
        switch self {
        case .ordinary, .help: true
        case .application, .window: false
        }
    }
}

// MARK: - MenuBar + GTK

extension MenuBar {
    /// The application's menu bar when its delegate gives none: none, because GNOME's windows have no menu bar, and the
    /// webview gives the page its editing keys by itself.
    static var platformDefault: MenuBar? {
        nil
    }
}

// MARK: - GTKMenuItem + ResolvedMenuItem

extension GTKMenuItem {
    /// Creates GTK's form of an item.
    ///
    /// - Parameters:
    ///   - item: The item.
    ///   - canClose: Whether the window can be closed, without which Close is disabled.
    init(_ item: ResolvedMenuItem, canClose: Bool) {
        switch item.kind {
        case .separator:
            self = .separator
        case let .submenu(children, _):
            self.init(
                kind: .submenu(children.map { GTKMenuItem($0, canClose: canClose) }),
                id: item.id,
                title: Self.title(item.title),
                isEnabled: item.isEnabled
            )
        case .standard, .action:
            var isEnabled = item.isEnabled
            if case .standard(.close) = item.kind {
                isEnabled = isEnabled && canClose
            }
            self.init(
                kind: .command,
                id: item.id,
                title: Self.title(item.title),
                isEnabled: isEnabled,
                isChecked: item.isChecked ? true : nil,
                shortcut: item.shortcut.map(Shortcut.init),
                interceptsShortcut: item.takesShortcutFirst
            )
        }
    }

    /// A title in which `&` marks the mnemonic, and `&&` is an `&`, as GTK writes it, with `_` and `__`.
    static func title(_ title: String) -> String {
        var result = ""
        var characters = title.makeIterator()
        while let character = characters.next() {
            switch character {
            case "&":
                if let next = characters.next() {
                    result += next == "&" ? "&" : next == "_" ? "__" : "_" + String(next)
                }
            case "_":
                result += "__"
            default:
                result.append(character)
            }
        }
        return result
    }
}

// MARK: - GTKMenuItem.Shortcut + KeyboardShortcut

extension GTKMenuItem.Shortcut {
    /// Creates GTK's form of a shortcut: ⌘ and ⌃ are both Control, and ⌥ is Alt.
    init(_ shortcut: KeyboardShortcut) {
        let keyval: Int32 = switch shortcut.key {
        case let .character(character):
            Int32(bitPattern: gdk_unicode_to_keyval(character.unicodeScalars.first.map(\.value) ?? 0))
        case .delete, .forwardDelete: GDK_KEY_Delete
        case .backspace: GDK_KEY_BackSpace
        case .escape: GDK_KEY_Escape
        case .return: GDK_KEY_Return
        case .tab: GDK_KEY_Tab
        case .space: GDK_KEY_space
        case .upArrow: GDK_KEY_Up
        case .downArrow: GDK_KEY_Down
        case .leftArrow: GDK_KEY_Left
        case .rightArrow: GDK_KEY_Right
        case .home: GDK_KEY_Home
        case .end: GDK_KEY_End
        case .pageUp: GDK_KEY_Page_Up
        case .pageDown: GDK_KEY_Page_Down
        case let .function(number): GDK_KEY_F1 + Int32(number - 1)
        }
        var modifiers: UInt32 = 0
        if !shortcut.modifiers.isDisjoint(with: [.command, .control]) {
            modifiers |= GDK_CONTROL_MASK.rawValue
        }
        if shortcut.modifiers.contains(.shift) {
            modifiers |= GDK_SHIFT_MASK.rawValue
        }
        if shortcut.modifiers.contains(.option) {
            modifiers |= GDK_ALT_MASK.rawValue
        }
        self.init(keyval: UInt32(bitPattern: keyval), modifiers: modifiers)
    }
}
