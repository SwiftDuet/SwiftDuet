// MARK: - GTKMenuItem

/// An item of a menu bar as GTK's thread makes it: a GTK action with its shortcut, a submenu, or a separator.
struct GTKMenuItem: Sendable, Equatable {
    /// What an item is.
    enum Kind: Sendable, Equatable {
        /// An item that does something.
        case command
        /// An item that opens a menu of its own.
        case submenu([GTKMenuItem])
        /// A line that separates groups of items.
        case separator
    }

    /// A shortcut, as GTK has it: a key and its modifiers.
    struct Shortcut: Sendable, Equatable {
        /// GDK's value of the key, such as `GDK_KEY_q`.
        var keyval: UInt32
        /// GDK's modifiers, a `GdkModifierType`.
        var modifiers: UInt32
    }

    var kind: Kind
    /// The identifier that the item's choice is reported with.
    var id: MenuItemID = 0
    /// The title, in which `_` marks the mnemonic.
    var title = ""
    var isEnabled = true
    /// Whether the item has a check mark, or `nil` for an item that has none to show.
    var isChecked: Bool?
    var shortcut: Shortcut?
    /// Whether the shortcut reaches the menu before the page.
    var interceptsShortcut = false

    /// A separator.
    static let separator = GTKMenuItem(kind: .separator)
}
