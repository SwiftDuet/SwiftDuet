import WindowsLayer

// MARK: - StandardMenuItem + Win32

/// Windows platform metadata for standard menu items.
extension StandardMenuItem {
    /// Whether this item is supported on Windows (editing commands, Close, and Exit; macOS-only items are omitted).
    var platformIsAvailable: Bool {
        switch self {
        case .quit, .undo, .redo, .cut, .copy, .paste, .delete, .selectAll, .close: true
        case .about, .services, .hide, .hideOthers, .showAll, .minimize, .zoom, .toggleFullScreen, .bringAllToFront:
            false
        }
    }

    /// Default Windows keyboard shortcut for this item, or `nil` if none (Exit has no shortcut; Alt+F4 closes windows).
    var platformShortcut: KeyboardShortcut? {
        switch self {
        case .undo: "z"
        case .redo: "y"
        case .cut: "x"
        case .copy: "c"
        case .paste: "v"
        case .delete: KeyboardShortcut(.delete, modifiers: [])
        case .selectAll: "a"
        case .close: "w"
        case .about, .services, .hide, .hideOthers, .showAll, .quit, .minimize, .zoom, .toggleFullScreen,
             .bringAllToFront: nil
        }
    }

    /// Corresponding WindowsLayer webview editing command, or `nil` for non-editing items.
    var editCommand: WLEditCommand? {
        switch self {
        case .undo: .undo
        case .redo: .redo
        case .cut: .cut
        case .copy: .copy
        case .paste: .paste
        case .delete: .delete
        case .selectAll: .selectAll
        default: nil
        }
    }
}

// MARK: - KeyboardShortcut + Win32

extension KeyboardShortcut {
    /// The shortcut as Windows tells it apart from others: ``Modifiers/command`` and ``Modifiers/control`` are both
    /// Ctrl, and ``Key/delete`` and ``Key/forwardDelete`` are both Delete, so two items with such shortcuts are caught
    /// as having the same one.
    var platformEquivalent: KeyboardShortcut {
        var modifiers = self.modifiers
        if !modifiers.isDisjoint(with: [.command, .control]) {
            modifiers.subtract(.control)
            modifiers.insert(.command)
        }
        return .init(key == .forwardDelete ? .delete : key, modifiers: modifiers)
    }
}

// MARK: - MenuItem + Win32

extension MenuItem {
    /// Default Settings shortcut on Windows (`Ctrl+,`, matching Windows Terminal and Visual Studio Code).
    static var platformSettingsShortcut: KeyboardShortcut? {
        ","
    }
}

// MARK: - Menu.Role + Win32

extension Menu.Role {
    /// Whether this menu role is shown on Windows (the application and Window menus are macOS-only).
    var platformIsShown: Bool {
        switch self {
        case .ordinary, .help: true
        case .application, .window: false
        }
    }
}

// MARK: - MenuBar + Win32

@MainActor
extension MenuBar {
    /// Default application menu bar when the delegate does not provide one (`nil` on Windows, as windows need no
    /// fallback menu bar).
    static var platformDefault: MenuBar? {
        nil
    }
}

// MARK: - ResolvedMenuItem + WLMenuItem

extension ResolvedMenuItem {
    /// Flattens `menus` into pre-order ``WLMenuItem`` entries (each submenu immediately followed by its children), with
    /// strings stored in `memory`.
    ///
    /// - Parameters:
    ///   - menus: Top-level menus of a menu bar, or items of a popup menu.
    ///   - canClose: Whether the window can be closed (disables the standard Close item when `false`).
    ///   - memory: Arena keeping the UTF-16 title strings alive during the C call.
    static func layerItems(_ menus: [ResolvedMenuItem], canClose: Bool, memory: LayerMemory) -> [WLMenuItem] {
        var items: [WLMenuItem] = []
        /// Appends a menu level in pre-order.
        func add(_ level: [ResolvedMenuItem]) {
            for item in level {
                var layerItem = WLMenuItem()
                layerItem.identifier = item.id
                layerItem.isEnabled = true
                layerItem.interceptsShortcut = true
                switch item.kind {
                case .separator:
                    layerItem.kind = .separator
                    items.append(layerItem)
                case let .submenu(children, _):
                    layerItem.kind = .submenu
                    layerItem.title = memory.text(item.title)
                    layerItem.isEnabled = item.isEnabled
                    layerItem.count = children.count
                    items.append(layerItem)
                    add(children)
                case let .standard(standard):
                    layerItem.isEnabled = item.isEnabled && (standard != .close || canClose)
                    items.append(item.layerCommand(layerItem, memory: memory))
                case .action:
                    layerItem.isEnabled = item.isEnabled
                    items.append(item.layerCommand(layerItem, memory: memory))
                }
            }
        }
        add(menus)
        return items
    }

    /// Populates a command ``WLMenuItem`` from this resolved item.
    private func layerCommand(_ item: WLMenuItem, memory: LayerMemory) -> WLMenuItem {
        var item = item
        item.kind = .command
        item.title = memory.text(title)
        item.isChecked = isChecked
        if let shortcut, let layerShortcut = WLShortcut(shortcut) {
            item.hasShortcut = true
            item.shortcut = layerShortcut
        }
        item.interceptsShortcut = takesShortcutFirst
        return item
    }
}

// MARK: - WLShortcut + KeyboardShortcut

extension WLShortcut {
    /// Converts a ``KeyboardShortcut`` to ``WLShortcut`` (mapping both Command and Control to Ctrl, and Option to Alt).
    /// Returns `nil` for multi-UTF-16 characters or unsupported function keys.
    init?(_ shortcut: KeyboardShortcut) {
        var virtualKey: UInt16 = 0
        var character: UInt16 = 0
        switch shortcut.key {
        case let .character(value):
            guard value.utf16.count == 1, let unit = value.utf16.first else {
                return nil
            }
            character = unit
        case .backspace: virtualKey = 0x08 // VK_BACK
        case .tab: virtualKey = 0x09 // VK_TAB
        case .return: virtualKey = 0x0D // VK_RETURN
        case .escape: virtualKey = 0x1B // VK_ESCAPE
        case .space: virtualKey = 0x20 // VK_SPACE
        case .pageUp: virtualKey = 0x21 // VK_PRIOR
        case .pageDown: virtualKey = 0x22 // VK_NEXT
        case .end: virtualKey = 0x23 // VK_END
        case .home: virtualKey = 0x24 // VK_HOME
        case .leftArrow: virtualKey = 0x25 // VK_LEFT
        case .upArrow: virtualKey = 0x26 // VK_UP
        case .rightArrow: virtualKey = 0x27 // VK_RIGHT
        case .downArrow: virtualKey = 0x28 // VK_DOWN
        case .delete, .forwardDelete: virtualKey = 0x2E // VK_DELETE
        case let .function(number):
            guard (1 ... 24).contains(number) else {
                return nil
            }
            virtualKey = 0x70 + UInt16(number - 1) // VK_F1…VK_F24
        }
        self.init(
            virtualKey: virtualKey,
            character: character,
            control: !shortcut.modifiers.isDisjoint(with: [.command, .control]),
            shift: shortcut.modifiers.contains(.shift),
            alt: shortcut.modifiers.contains(.option)
        )
    }
}
