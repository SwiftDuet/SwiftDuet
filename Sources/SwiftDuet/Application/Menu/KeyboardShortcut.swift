// MARK: - KeyboardShortcut

/// Key and modifier combination triggering a ``MenuItem`` or a ``Hotkey`` from the keyboard.
///
/// String/character literals default to ``Modifiers/command`` (`⌘` on macOS, `Ctrl` on Windows and Linux):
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
/// Custom items and non-editing standard items (such as ``MenuItem/quit`` or ``MenuItem/close``) handle shortcuts in
/// the menu bar before the web page; editing standard items (such as ``MenuItem/copy``) go to the web page first.
/// Disabled items pass their key events through to the page.
public struct KeyboardShortcut: Sendable, Hashable, ExpressibleByExtendedGraphemeClusterLiteral {
    /// Modifier keys held alongside the primary key.
    ///
    /// | Modifier | macOS | Windows / Linux |
    /// |---|---|---|
    /// | ``command`` | `⌘` Command | `Ctrl` |
    /// | ``shift`` | `⇧` Shift | `Shift` |
    /// | ``option`` | `⌥` Option | `Alt` |
    /// | ``control`` | `⌃` Control | `Ctrl` |
    ///
    /// Prefer ``command`` for application shortcuts. On Windows and Linux, ``control`` maps to the same modifier key as
    /// ``command``.
    public struct Modifiers: OptionSet, Sendable, Hashable {
        /// Bitmask representation.
        public let rawValue: Int

        /// Creates a modifier set from its raw bitmask.
        ///
        /// - Parameter rawValue: Bitmask value.
        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        /// `⌘` Command on macOS; `Ctrl` on Windows and Linux.
        public static let command = Modifiers(rawValue: 1 << 0)

        /// `⇧` Shift.
        public static let shift = Modifiers(rawValue: 1 << 1)

        /// `⌥` Option on macOS; `Alt` on Windows and Linux.
        public static let option = Modifiers(rawValue: 1 << 2)

        /// `⌃` Control on macOS; `Ctrl` on Windows and Linux (equivalent to ``command`` there).
        public static let control = Modifiers(rawValue: 1 << 3)
    }

    /// Primary keyboard key.
    public enum Key: Sendable, Hashable {
        /// Lowercase printable character key (e.g. `s`, `1`, `,`). Windows matches against the active keyboard layout.
        case character(Character)
        /// Selection delete key (`⌫` on macOS, `Delete` on Windows/Linux).
        case delete
        /// Backward delete key (`⌫` on macOS, `Backspace` on Windows/Linux).
        case backspace
        /// Forward delete key (`⌦` on macOS, `Delete` on Windows/Linux).
        case forwardDelete
        /// Escape key.
        case escape
        /// Return (`↩` on macOS) or Enter (Windows/Linux).
        case `return`
        /// Tab (`⇥`).
        case tab
        /// Space bar.
        case space
        /// Up arrow (`↑`).
        case upArrow
        /// Down arrow (`↓`).
        case downArrow
        /// Left arrow (`←`).
        case leftArrow
        /// Right arrow (`→`).
        case rightArrow
        /// Home (`↖` on macOS).
        case home
        /// End (`↘` on macOS).
        case end
        /// Page Up (`⇞` on macOS).
        case pageUp
        /// Page Down (`⇟` on macOS).
        case pageDown
        /// Function key `F1`–`F12` (out-of-range numbers log a programming error and omit the shortcut).
        case function(Int)
    }

    /// Primary key.
    public let key: Key

    /// Modifier keys held with ``key``.
    public let modifiers: Modifiers

    /// Creates a shortcut from a key and modifier mask.
    ///
    /// ```swift
    /// KeyboardShortcut(.delete, modifiers: [.command])   // ⌘⌫, Ctrl+Delete
    /// ```
    ///
    /// - Parameters:
    ///   - key: Primary key.
    ///   - modifiers: Held modifiers (defaults to ``Modifiers/command``).
    public init(_ key: Key, modifiers: Modifiers = .command) {
        self.key = key
        self.modifiers = modifiers
    }

    /// Creates a shortcut from a lowercase character and modifier mask.
    ///
    /// - Parameters:
    ///   - character: Lowercase key character (such as `s` or `,`).
    ///   - modifiers: Held modifiers (defaults to ``Modifiers/command``).
    public init(_ character: Character, modifiers: Modifiers = .command) {
        self.init(.character(character), modifiers: modifiers)
    }

    /// Creates a command-modified shortcut from a character literal.
    ///
    /// ```swift
    /// let save: KeyboardShortcut = "s"   // ⌘S, Ctrl+S
    /// ```
    ///
    /// - Parameter value: Lowercase key character.
    public init(extendedGraphemeClusterLiteral value: Character) {
        self.init(value)
    }

    /// The shortcut as Windows and Linux tell it apart from others: ``Modifiers/command`` and ``Modifiers/control`` are
    /// both Ctrl, and ``Key/delete`` and ``Key/forwardDelete`` are both Delete, so two items with such shortcuts are
    /// caught as having the same one.
    var withControlForCommand: KeyboardShortcut {
        var modifiers = self.modifiers
        if !modifiers.isDisjoint(with: [.command, .control]) {
            modifiers.subtract(.control)
            modifiers.insert(.command)
        }
        return .init(key == .forwardDelete ? .delete : key, modifiers: modifiers)
    }

    /// Validates the shortcut of `item`, logging a programming error and returning `nil` if it breaks a rule. An
    /// uppercase letter is one too, but it's taken in lowercase.
    ///
    /// Shortcuts that the page doesn't see require a modifier key other than Shift (unless using a function key) so
    /// they
    /// never shadow normal typing or text navigation on the web page.
    ///
    /// - Parameters:
    ///   - item: What has the shortcut, as the messages name it.
    ///   - takesKeyFirst: Whether the shortcut is taken before the page sees the key.
    func checked(for item: String, takesKeyFirst: Bool) -> KeyboardShortcut? {
        var shortcut = self
        var isFunctionKey = false
        switch key {
        case let .character(character):
            if character.isUppercase, let lowercase = String(character).lowercased().first {
                programmingError(
                    "\(item) has the shortcut '\(text)', in uppercase: write letters in lowercase, and add .shift to "
                        + "the modifiers"
                )
                shortcut = KeyboardShortcut(lowercase, modifiers: modifiers)
            }
            let isControl = character.unicodeScalars.contains { $0.properties.generalCategory == .control }
            if character.isWhitespace || isControl {
                programmingError(
                    "\(item) has a shortcut whose character isn't a key: use .space, .return or .tab; it is left out"
                )
                return nil
            }
        case let .function(number):
            guard (1 ... 12).contains(number) else {
                programmingError("\(item) has the shortcut F\(number): function keys go from F1 to F12; it is left out")
                return nil
            }
            isFunctionKey = true
        default:
            break
        }
        if takesKeyFirst, !isFunctionKey, modifiers.isDisjoint(with: [.command, .control, .option]) {
            programmingError(
                "\(item) has the shortcut '\(shortcut.text)', which would take the key from the page: add .command, "
                    + ".control or .option; it is left out"
            )
            return nil
        }
        return shortcut
    }

    /// Diagnostic string representation (such as `"command+shift+s"`).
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
