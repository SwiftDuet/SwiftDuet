// MARK: - Hotkey

/// Keyboard shortcut that runs an action without a menu item, in a window or from any application.
///
/// A window lists the hotkeys that work while it has the focus in ``Window/hotkeys``, and the application lists those
/// that work from anywhere, even while another application has the focus, in ``Desktop/globalHotkeys``:
///
/// ```swift
/// final class MachineWindow: Window {
///     override var hotkeys: [Hotkey] {
///         [
///             Hotkey("refill", description: "Refill the machine", shortcut: "r") { self.refill() },
///         ]
///     }
/// }
///
/// Desktop.shared.globalHotkeys = [
///     Hotkey(
///         "show-machine",
///         description: "Show the vending machine",
///         shortcut: KeyboardShortcut("v", modifiers: [.command, .shift])
///     ) { machineWindow.activate() },
/// ]
/// ```
///
/// When a window and the application have a hotkey with the same ``shortcut``, the window's has priority: see
/// ``Desktop/globalHotkeys``.
///
/// The shortcut follows the rules of ``KeyboardShortcut``: except for the function keys, it needs
/// ``KeyboardShortcut/Modifiers/command``, ``KeyboardShortcut/Modifiers/control`` or
/// ``KeyboardShortcut/Modifiers/option``. Two hotkeys of the same list can't have the same ``id`` or the same shortcut.
/// Breaking a rule is a programming error, and the hotkey is left out.
public struct Hotkey: Sendable, Identifiable {
    /// Identifier of the hotkey, unique in its list and the same in every run of the application.
    ///
    /// On Linux, the desktop knows a global hotkey by it, and may keep the keys that the user chose for it.
    public let id: String

    /// What the hotkey does, in a few words and in the user's language.
    ///
    /// On Linux, the desktop shows it to the user when it asks about a global hotkey, and in its settings.
    public let description: String

    /// The keys that run the action.
    public let shortcut: KeyboardShortcut

    /// What the hotkey does when the user presses it.
    let action: @MainActor () -> Void

    /// Creates a hotkey.
    ///
    /// - Parameters:
    ///   - id: Identifier, unique in the list where the hotkey goes, such as `show-machine`.
    ///   - description: What the hotkey does, in a few words and in the user's language.
    ///   - shortcut: The keys that run `action`.
    ///   - action: Synchronous `@MainActor` closure invoked when the user presses the keys.
    public init(
        _ id: String,
        description: String,
        shortcut: KeyboardShortcut,
        action: @escaping @MainActor () -> Void
    ) {
        self.id = id
        self.description = description
        self.shortcut = shortcut
        self.action = action
    }
}
