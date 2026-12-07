import WindowsLayerBindings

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
    var editCommand: WebView2Control.EditCommand? {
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

// MARK: - Win32Window.MenuItem + ResolvedMenuItem

extension Win32Window.MenuItem {
    /// Creates the layer's form of an item.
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
                kind: .submenu(children.map { Win32Window.MenuItem($0, canClose: canClose) }),
                identifier: item.id,
                title: item.title,
                isEnabled: item.isEnabled
            )
        case let .standard(standard):
            self.init(
                kind: .command,
                identifier: item.id,
                title: item.title,
                isEnabled: item.isEnabled && (standard != .close || canClose),
                isChecked: item.isChecked,
                shortcut: item.shortcut.map(Win32Window.Shortcut.init),
                interceptsShortcut: item.takesShortcutFirst
            )
        case .action:
            self.init(
                kind: .command,
                identifier: item.id,
                title: item.title,
                isEnabled: item.isEnabled,
                isChecked: item.isChecked,
                shortcut: item.shortcut.map(Win32Window.Shortcut.init),
                interceptsShortcut: item.takesShortcutFirst
            )
        }
    }
}

// MARK: - Win32Window.Shortcut + KeyboardShortcut

extension Win32Window.Shortcut {
    /// Creates the layer's form of a shortcut: ⌘ and ⌃ are both Ctrl, and ⌥ is Alt.
    init(_ shortcut: KeyboardShortcut) {
        let key: Key = switch shortcut.key {
        case let .character(character): .character(character)
        case .delete, .forwardDelete: .delete
        case .backspace: .backspace
        case .escape: .escape
        case .return: .return
        case .tab: .tab
        case .space: .space
        case .upArrow: .upArrow
        case .downArrow: .downArrow
        case .leftArrow: .leftArrow
        case .rightArrow: .rightArrow
        case .home: .home
        case .end: .end
        case .pageUp: .pageUp
        case .pageDown: .pageDown
        case let .function(number): .function(number)
        }
        self.init(
            key,
            control: !shortcut.modifiers.isDisjoint(with: [.command, .control]),
            shift: shortcut.modifiers.contains(.shift),
            alt: shortcut.modifiers.contains(.option)
        )
    }
}
