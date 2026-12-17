// MARK: - KeyboardShortcut

/// Key and modifier combination triggering a ``MenuItem`` from the keyboard.
///
/// String/character literals default to ``Modifiers/command`` (`⌘` on macOS, `Ctrl` on Windows and Linux):
///
/// ```swift
/// MenuItem("&Save", shortcut: "s") { save() }                                         // ⌘S, Ctrl+S
/// MenuItem("Save &As…", shortcut: KeyboardShortcut("s", modifiers: [.command, .shift])) { saveAs() }
/// MenuItem("&Reload", shortcut: KeyboardShortcut(.function(5), modifiers: [])) { reload() }
/// ```
///
/// Write character keys in lowercase and combine ``Modifiers/shift`` explicitly (uppercase characters log a programming
/// error and normalise to lowercase). Except for function keys, shortcuts must include ``Modifiers/command``,
/// ``Modifiers/control``, or ``Modifiers/option`` so they do not intercept plain typing or editing keys; whitespace and
/// control characters must use named ``Key`` cases instead. Duplicate shortcuts within the same menu bar also log a
/// programming error (only the first item keeps the shortcut).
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
