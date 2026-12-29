// MARK: - GTKMenuItem

/// Menu item representation consumed on ``GTKThread`` to build GTK actions, shortcuts, submenus, and separators.
struct GTKMenuItem: Sendable, Equatable {
    /// Item kind.
    enum Kind: Sendable, Equatable {
        /// Selectable command item.
        case command
        /// Submenu containing child items.
        case submenu([GTKMenuItem])
        /// Separator line between item groups.
        case separator
    }

    /// GDK keyval and modifier mask for a menu shortcut.
    struct Shortcut: Sendable, Equatable {
        /// GDK key symbol (e.g. `GDK_KEY_q`).
        var keyval: UInt32
        /// GDK modifier flags (`GdkModifierType`).
        var modifiers: UInt32
    }

    var kind: Kind
    /// Identifier reported when the item is activated.
    var id: MenuItemID = 0
    /// Display label with `_` marking the mnemonic.
    var title = ""
    var isEnabled = true
    /// Checkmark state, or `nil` for non-checkable items.
    var isChecked: Bool?
    var shortcut: Shortcut?
    /// Whether the shortcut is intercepted before key events reach the page.
    var interceptsShortcut = false

    /// Separator item.
    static let separator = GTKMenuItem(kind: .separator)
}

// MARK: - GTKHotkey

/// Window's hotkey as ``GTKThread`` takes it.
struct GTKHotkey: Sendable {
    /// Number reported when the user presses it.
    let number: MenuItemID
    /// The keys.
    let shortcut: GTKMenuItem.Shortcut
}
