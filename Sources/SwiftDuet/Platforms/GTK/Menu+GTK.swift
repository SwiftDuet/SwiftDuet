import CGTK

// MARK: - StandardMenuItem + GTK

/// Platform defaults and GNOME/GTK conventions for standard menu items.
extension StandardMenuItem {
    /// Whether this standard item is available on Linux (editing commands, Close, and Quit; others are macOS-only).
    var platformIsAvailable: Bool {
        switch self {
        case .quit, .undo, .redo, .cut, .copy, .paste, .delete, .selectAll, .close: true
        case .about, .services, .hide, .hideOthers, .showAll, .minimize, .zoom, .toggleFullScreen, .bringAllToFront:
            false
        }
    }

    /// GNOME-standard keyboard shortcut for this item on Linux, or `nil` if none.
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

    /// WebKit editing command name corresponding to this item, or `nil` for non-editing items.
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

// MARK: - KeyboardShortcut + GTK

extension KeyboardShortcut {
    /// The shortcut as GTK tells it apart from others: ``Modifiers/command`` and ``Modifiers/control`` are both Ctrl,
    /// and ``Key/delete`` and ``Key/forwardDelete`` are both Delete, so two items with such shortcuts are caught as
    /// having the same one.
    var platformEquivalent: KeyboardShortcut {
        var modifiers = self.modifiers
        if !modifiers.isDisjoint(with: [.command, .control]) {
            modifiers.subtract(.control)
            modifiers.insert(.command)
        }
        return .init(key == .forwardDelete ? .delete : key, modifiers: modifiers)
    }
}

// MARK: - MenuItem + GTK

extension MenuItem {
    /// Default Linux shortcut for the Settings menu item (`Ctrl+,`), following GNOME conventions.
    static var platformSettingsShortcut: KeyboardShortcut? {
        ","
    }
}

// MARK: - Menu.Role + GTK

extension Menu.Role {
    /// Whether menus with this role are shown on Linux (application and Window menus are macOS-specific).
    var platformIsShown: Bool {
        switch self {
        case .ordinary, .help: true
        case .application, .window: false
        }
    }
}

// MARK: - MenuBar + GTK

@MainActor
extension MenuBar {
    /// Default menu bar on Linux when the delegate omits one (`nil`, matching GNOME's lack of a window menu bar, since
    /// WebKit handles standard editing shortcuts directly).
    static var platformDefault: MenuBar? {
        nil
    }
}

// MARK: - GTKMenuItem + ResolvedMenuItem

extension GTKMenuItem {
    /// Converts a platform-neutral resolved menu item into its GTK representation.
    ///
    /// - Parameters:
    ///   - item: The resolved menu item.
    ///   - canClose: Whether the owning window can close (disables the Close item when `false`).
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

    /// Converts `&` mnemonic markers and `&&` escapes into GTK's underscore (`_`) mnemonic syntax.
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
    /// Converts a SwiftDuet shortcut into GTK's representation, mapping both Command and Control to `Control` and
    /// Option to `Alt`.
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
