import WindowsLayer

// MARK: - StandardMenuItem + Win32

/// What the platform-neutral core reads about the standard menu items, taken from Windows's conventions.
extension StandardMenuItem {
    /// Whether Windows has the item: those of editing, Close and Exit. The others are macOS's.
    var platformIsAvailable: Bool {
        switch self {
        case .quit, .undo, .redo, .cut, .copy, .paste, .delete, .selectAll, .close: true
        case .about, .services, .hide, .hideOthers, .showAll, .minimize, .zoom, .toggleFullScreen, .bringAllToFront:
            false
        }
    }

    /// The item's title on Windows, with its mnemonic.
    var platformTitle: String {
        switch self {
        case .about: "&About \(PlatformApplication.name)"
        case .services: "&Services"
        case .hide: "&Hide \(PlatformApplication.name)"
        case .hideOthers: "Hide &Others"
        case .showAll: "Show &All"
        case .quit: "E&xit"
        case .undo: "&Undo"
        case .redo: "&Redo"
        case .cut: "Cu&t"
        case .copy: "&Copy"
        case .paste: "&Paste"
        case .delete: "&Delete"
        case .selectAll: "Select &All"
        case .close: "&Close"
        case .minimize: "Mi&nimize"
        case .zoom: "&Zoom"
        case .toggleFullScreen: "&Full Screen"
        case .bringAllToFront: "&Bring All to Front"
        }
    }

    /// The item's shortcut on Windows, or `nil` for none. Exit has none: Alt+F4 closes a window.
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

    /// The command with which the webview does an editing item, or `nil` for the others.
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

// MARK: - MenuItem + Win32

extension MenuItem {
    /// The title of the Settings item on Windows, with its mnemonic.
    static var platformSettingsTitle: String {
        "&Settings…"
    }

    /// The shortcut of the Settings item on Windows, Ctrl+, as Windows Terminal and Visual Studio Code have it.
    static var platformSettingsShortcut: KeyboardShortcut? {
        ","
    }
}

// MARK: - Menu.Role + Win32

extension Menu.Role {
    /// Whether Windows shows a menu with this role: the application menu and the Window menu are macOS's.
    var platformIsShown: Bool {
        switch self {
        case .ordinary, .help: true
        case .application, .window: false
        }
    }
}

// MARK: - MenuBar + Win32

extension MenuBar {
    /// The application's menu bar when its delegate gives none: none, because a Windows window needs none.
    static var platformDefault: MenuBar? {
        nil
    }
}

// MARK: - ResolvedMenuItem + WLMenuItem

extension ResolvedMenuItem {
    /// The layer's form of menus, in order: each item followed by its submenu's, with texts that live as long as
    /// `memory`.
    ///
    /// - Parameters:
    ///   - menus: The menus along a menu bar, or the items of a menu shown on its own.
    ///   - canClose: Whether the window can be closed, without which Close is disabled.
    ///   - memory: What keeps the texts.
    static func layerItems(_ menus: [ResolvedMenuItem], canClose: Bool, memory: LayerMemory) -> [WLMenuItem] {
        var items: [WLMenuItem] = []
        /// Adds the items of a level, each followed by its submenu's.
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

    /// The layer's form of an item that the user chooses, from what `item` already has.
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
    /// Creates the layer's form of a shortcut, in which ⌘ and ⌃ are both Ctrl, and ⌥ is Alt; `nil` for a character that
    /// isn't a single UTF-16 unit, or a function key that Windows doesn't have.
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
