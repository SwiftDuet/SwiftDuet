import AppKit

// MARK: - StandardMenuItem + AppKit

/// What the platform-neutral core reads about the standard menu items, taken from macOS's conventions.
extension StandardMenuItem {
    /// Whether macOS has the item. It has them all.
    var platformIsAvailable: Bool {
        true
    }

    /// The item's title on macOS.
    var platformTitle: String {
        let name = PlatformApplication.name
        return switch self {
        case .about: "About \(name)"
        case .services: "Services"
        case .hide: "Hide \(name)"
        case .hideOthers: "Hide Others"
        case .showAll: "Show All"
        case .quit: "Quit \(name)"
        case .undo: "Undo"
        case .redo: "Redo"
        case .cut: "Cut"
        case .copy: "Copy"
        case .paste: "Paste"
        case .delete: "Delete"
        case .selectAll: "Select All"
        case .close: "Close"
        case .minimize: "Minimize"
        case .zoom: "Zoom"
        case .toggleFullScreen: "Enter Full Screen"
        case .bringAllToFront: "Bring All to Front"
        }
    }

    /// The item's shortcut on macOS, or `nil` for none.
    var platformShortcut: KeyboardShortcut? {
        switch self {
        case .hide: "h"
        case .hideOthers: KeyboardShortcut("h", modifiers: [.command, .option])
        case .quit: "q"
        case .undo: "z"
        case .redo: KeyboardShortcut("z", modifiers: [.command, .shift])
        case .cut: "x"
        case .copy: "c"
        case .paste: "v"
        case .selectAll: "a"
        case .close: "w"
        case .minimize: "m"
        case .toggleFullScreen: KeyboardShortcut("f", modifiers: [.command, .control])
        case .about, .services, .showAll, .delete, .zoom, .bringAllToFront: nil
        }
    }

    /// The action that the item sends along the responder chain, or `nil` for Services, which is a submenu.
    var appKitAction: Selector? {
        switch self {
        case .about: #selector(NSApplication.orderFrontStandardAboutPanel(_:))
        case .services: nil
        case .hide: #selector(NSApplication.hide(_:))
        case .hideOthers: #selector(NSApplication.hideOtherApplications(_:))
        case .showAll: #selector(NSApplication.unhideAllApplications(_:))
        case .quit: #selector(NSApplication.terminate(_:))
        // NSResponder declares them only informally, through NSUndoManager's responders.
        case .undo: Selector(("undo:"))
        case .redo: Selector(("redo:"))
        case .cut: #selector(NSText.cut(_:))
        case .copy: #selector(NSText.copy(_:))
        case .paste: #selector(NSText.paste(_:))
        case .delete: #selector(NSText.delete(_:))
        case .selectAll: #selector(NSText.selectAll(_:))
        case .close: #selector(NSWindow.performClose(_:))
        case .minimize: #selector(NSWindow.performMiniaturize(_:))
        case .zoom: #selector(NSWindow.performZoom(_:))
        case .toggleFullScreen: #selector(NSWindow.toggleFullScreen(_:))
        case .bringAllToFront: #selector(NSApplication.arrangeInFront(_:))
        }
    }
}

// MARK: - MenuItem + AppKit

extension MenuItem {
    /// The title of the Settings item on macOS: Settings…, as macOS 13 named it, or Preferences… before.
    static var platformSettingsTitle: String {
        if #available(macOS 13, *) {
            "Settings…"
        }
        else {
            "Preferences…"
        }
    }

    /// The shortcut of the Settings item on macOS, ⌘,.
    static var platformSettingsShortcut: KeyboardShortcut? {
        ","
    }
}

// MARK: - Menu.Role + AppKit

extension Menu.Role {
    /// Whether macOS shows a menu with this role. It shows them all.
    var platformIsShown: Bool {
        true
    }
}

// MARK: - MenuBar + AppKit

extension MenuBar {
    /// The application's menu bar when its delegate gives none: the standard one, because a macOS application always
    /// has a menu bar, and the page needs the Edit menu's shortcuts.
    static var platformDefault: MenuBar? {
        .standard
    }
}

// MARK: - KeyboardShortcut + AppKit

extension KeyboardShortcut {
    /// The shortcut as an `NSMenuItem` takes it: the key equivalent and its modifiers.
    var appKitKeyEquivalent: (key: String, modifiers: NSEvent.ModifierFlags) {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.command) {
            flags.insert(.command)
        }
        if modifiers.contains(.shift) {
            flags.insert(.shift)
        }
        if modifiers.contains(.option) {
            flags.insert(.option)
        }
        if modifiers.contains(.control) {
            flags.insert(.control)
        }
        let key = switch self.key {
        case let .character(character): String(character)
        case .delete, .backspace: "\u{8}"
        case .forwardDelete: Self.functionKey(NSDeleteFunctionKey)
        case .escape: "\u{1B}"
        case .return: "\r"
        case .tab: "\t"
        case .space: " "
        case .upArrow: Self.functionKey(NSUpArrowFunctionKey)
        case .downArrow: Self.functionKey(NSDownArrowFunctionKey)
        case .leftArrow: Self.functionKey(NSLeftArrowFunctionKey)
        case .rightArrow: Self.functionKey(NSRightArrowFunctionKey)
        case .home: Self.functionKey(NSHomeFunctionKey)
        case .end: Self.functionKey(NSEndFunctionKey)
        case .pageUp: Self.functionKey(NSPageUpFunctionKey)
        case .pageDown: Self.functionKey(NSPageDownFunctionKey)
        case let .function(number): Self.functionKey(NSF1FunctionKey + number - 1)
        }
        return (key, flags)
    }

    /// The character that AppKit gives a key without one, such as an arrow.
    private static func functionKey(_ code: Int) -> String {
        UnicodeScalar(UInt32(code)).map { String(Character($0)) } ?? ""
    }
}
