import AppKit

// MARK: - StandardMenuItem + AppKit

/// macOS conventions and AppKit selector mappings for standard menu items.
extension StandardMenuItem {
    /// Whether this item is available on macOS (all standard items are supported).
    var platformIsAvailable: Bool {
        true
    }

    /// Standard macOS keyboard shortcut for this item, or `nil` if none.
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

    /// Action selector sent along the AppKit responder chain, or `nil` for the Services submenu.
    var appKitAction: Selector? {
        switch self {
        case .about: #selector(NSApplication.orderFrontStandardAboutPanel(_:))
        case .services: nil
        case .hide: #selector(NSApplication.hide(_:))
        case .hideOthers: #selector(NSApplication.hideOtherApplications(_:))
        case .showAll: #selector(NSApplication.unhideAllApplications(_:))
        case .quit: #selector(NSApplication.terminate(_:))
        // Declared informally via NSResponder/NSUndoManager rather than a public selector symbol.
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
    /// Default macOS shortcut for Settings (`⌘,`).
    static var platformSettingsShortcut: KeyboardShortcut? {
        ","
    }
}

// MARK: - Menu.Role + AppKit

extension Menu.Role {
    /// Whether menus with this role are displayed on macOS (all roles are displayed).
    var platformIsShown: Bool {
        true
    }
}

// MARK: - MenuBar + AppKit

@MainActor
extension MenuBar {
    /// Default macOS menu bar when the delegate specifies none (``.standard``, because macOS apps always require a menu
    /// bar for standard Edit shortcuts).
    static var platformDefault: MenuBar? {
        .standard
    }
}

// MARK: - KeyboardShortcut + AppKit

extension KeyboardShortcut {
    /// The shortcut as macOS tells it apart from others: ``Key/delete`` and ``Key/backspace`` are both ⌫, so two items
    /// with them are caught as having the same shortcut.
    var platformEquivalent: KeyboardShortcut {
        key == .backspace ? KeyboardShortcut(.delete, modifiers: modifiers) : self
    }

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

    /// Converts a non-printable AppKit function key constant into a single-character `NSMenuItem` key equivalent
    /// string.
    private static func functionKey(_ code: Int) -> String {
        UnicodeScalar(UInt32(code)).map { String(Character($0)) } ?? ""
    }
}
