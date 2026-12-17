// MARK: - KeyboardShortcut

/// A key, and the modifier keys held with it, that chooses a ``MenuItem`` from the keyboard.
///
/// A single character is a shortcut with ``Modifiers/command``, which is ⌘ on macOS and Ctrl on Windows, so the same
/// shortcut follows each platform's convention:
///
/// ```swift
/// MenuItem("&Save", shortcut: "s") { save() }                                         // ⌘S, Ctrl+S
/// MenuItem("Save &As…", shortcut: KeyboardShortcut("s", modifiers: [.command, .shift])) { saveAs() }
/// MenuItem("&Reload", shortcut: KeyboardShortcut(.function(5), modifiers: [])) { reload() }
/// ```
///
/// Write letters in lowercase, and add ``Modifiers/shift`` for Shift: an uppercase letter is a programming error, and
/// the letter is taken in lowercase. Except for the function keys, a shortcut needs ``Modifiers/command``,
/// ``Modifiers/control`` or ``Modifiers/option``, so that it doesn't take from the page the keys that type and edit,
/// such as letters, Space, Return or the arrows; without one, it's a programming error, and it's left out. So is a
/// character that isn't a key, such as a space or a line break, which have keys of their own in ``Key``. Two items of a
/// menu bar with the same shortcut are a programming error too, and only the first keeps it; so are two that are the
/// same on the platform the application runs on, such as ``Modifiers/command`` and ``Modifiers/control`` with the same
/// key on Windows and Linux, or ``Key/delete`` and ``Key/backspace`` on macOS. These rules are checked when the menu
/// bar is read.
///
/// The shortcuts of items of your own, and of the standard items that aren't about editing, such as
/// ``MenuItem/quit`` or ``MenuItem/close``, reach the menu before the page, which doesn't receive the key. Those of the
/// editing items, such as ``MenuItem/copy``, reach the page first, and then the webview, as in a browser. An item that
/// isn't enabled leaves its key to the page.
public struct KeyboardShortcut: Sendable, Hashable, ExpressibleByExtendedGraphemeClusterLiteral {
    /// The modifier keys held with a key.
    ///
    /// | Modifier | macOS | Windows |
    /// |---|---|---|
    /// | ``command`` | ⌘ Command | Ctrl |
    /// | ``shift`` | ⇧ Shift | Shift |
    /// | ``option`` | ⌥ Option | Alt |
    /// | ``control`` | ⌃ Control | Ctrl |
    ///
    /// Use ``command`` for an application's commands: it's the key that each platform uses for them. On Windows,
    /// ``control`` is the same key, so a shortcut with both is the same as one with either.
    public struct Modifiers: OptionSet, Sendable, Hashable {
        /// The bits of the modifiers.
        public let rawValue: Int

        /// Creates modifiers from their bits.
        ///
        /// - Parameter rawValue: The bits of the modifiers.
        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        /// ⌘ Command on macOS, and Ctrl on Windows: the key of an application's commands.
        public static let command = Modifiers(rawValue: 1 << 0)

        /// ⇧ Shift.
        public static let shift = Modifiers(rawValue: 1 << 1)

        /// ⌥ Option on macOS, and Alt on Windows.
        public static let option = Modifiers(rawValue: 1 << 2)

        /// ⌃ Control on macOS, and Ctrl on Windows, where it's the same as ``command``.
        public static let control = Modifiers(rawValue: 1 << 3)
    }

    /// A key of the keyboard.
    public enum Key: Sendable, Hashable {
        /// The key that types a character, such as `s`, `1` or `,`, written in lowercase.
        ///
        /// On Windows, the keyboard's layout says which key types the character.
        case character(Character)
        /// The key that deletes a selection: ⌫ on macOS, and Delete on Windows.
        case delete
        /// ⌫ on macOS, and Backspace on Windows: the key that deletes backwards.
        case backspace
        /// ⌦ on macOS, and Delete on Windows: the key that deletes forwards.
        case forwardDelete
        /// Esc.
        case escape
        /// ↩ Return on macOS, and Enter on Windows.
        case `return`
        /// ⇥ Tab.
        case tab
        /// The space bar.
        case space
        /// ↑.
        case upArrow
        /// ↓.
        case downArrow
        /// ←.
        case leftArrow
        /// →.
        case rightArrow
        /// Home, or ↖ on macOS.
        case home
        /// End, or ↘ on macOS.
        case end
        /// Page Up, or ⇞ on macOS.
        case pageUp
        /// Page Down, or ⇟ on macOS.
        case pageDown
        /// A function key, from F1 to F12. Another number is a programming error, and the shortcut is left out.
        case function(Int)
    }

    /// The key.
    public let key: Key

    /// The modifier keys held with the key.
    public let modifiers: Modifiers

    /// Creates a shortcut from a key and its modifiers.
    ///
    /// ```swift
    /// KeyboardShortcut(.delete, modifiers: [.command])   // ⌘⌫, Ctrl+Delete
    /// ```
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - modifiers: The modifier keys held with it. The default is ``Modifiers/command``.
    public init(_ key: Key, modifiers: Modifiers = .command) {
        self.key = key
        self.modifiers = modifiers
    }

    /// Creates a shortcut from the character of a key and its modifiers.
    ///
    /// - Parameters:
    ///   - character: The character that the key types, in lowercase, such as `s` or `,`.
    ///   - modifiers: The modifier keys held with it. The default is ``Modifiers/command``.
    public init(_ character: Character, modifiers: Modifiers = .command) {
        self.init(.character(character), modifiers: modifiers)
    }

    /// Creates a shortcut with ``Modifiers/command`` from the character of a key, written as a literal.
    ///
    /// ```swift
    /// let save: KeyboardShortcut = "s"   // ⌘S, Ctrl+S
    /// ```
    ///
    /// - Parameter value: The character that the key types, in lowercase.
    public init(extendedGraphemeClusterLiteral value: Character) {
        self.init(value)
    }

    /// How the shortcut is written in messages, such as `command+shift+s`.
    var text: String {
        var names: [String] = []
        if modifiers.contains(.command) {
            names.append("command")
        }
        if modifiers.contains(.control) {
            names.append("control")
        }
        if modifiers.contains(.option) {
            names.append("option")
        }
        if modifiers.contains(.shift) {
            names.append("shift")
        }
        switch key {
        case let .character(character): names.append(String(character))
        case let .function(number): names.append("F\(number)")
        default: names.append("\(key)")
        }
        return names.joined(separator: "+")
    }
}
