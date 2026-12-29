// MARK: - ResolvedHotkey

/// Hotkey with a validated shortcut, and the number by which the platforms know it.
struct ResolvedHotkey: Sendable {
    /// Assigned identifier, which stays the same while the hotkey's ``Hotkey/id`` is in the list.
    let number: MenuItemID
    /// The hotkey's own identifier.
    let id: String
    /// What the hotkey does, for the user.
    let description: String
    /// Validated shortcut.
    let shortcut: KeyboardShortcut
    /// What the hotkey does when the user presses it.
    let action: @MainActor () -> Void

    /// Whether `other` is the same to the system, whatever its action.
    func isRegistered(as other: ResolvedHotkey) -> Bool {
        number == other.number && id == other.id && description == other.description && shortcut == other.shortcut
    }

    /// The hotkey as the application gave it, but with its shortcut validated.
    var hotkey: Hotkey {
        Hotkey(id, description: description, shortcut: shortcut, action: action)
    }
}

// MARK: - ResolvedHotkeys

/// Hotkeys of a window or of the application, without those that break a rule.
struct ResolvedHotkeys: Sendable {
    /// The hotkeys, in the order the application gave them.
    let hotkeys: [ResolvedHotkey]

    /// Creates an empty list.
    init() {
        hotkeys = []
    }

    /// Resolves `hotkeys`, reusing prior numbers from `identities` and leaving out those that break a rule after
    /// logging a programming error.
    ///
    /// - Parameters:
    ///   - hotkeys: The hotkeys as the application gave them.
    ///   - identities: Owner-scoped number allocator.
    ///   - owner: Owner description used in error messages (window class name or `"the application"`).
    ///   - menuShortcuts: The shortcuts of the owner's menu bar, as the platform tells them apart, which win.
    init(
        _ hotkeys: [Hotkey],
        identities: MenuItemIdentities,
        owner: String,
        menuShortcuts: Set<KeyboardShortcut> = []
    ) {
        identities.beginResolution()
        var ids: Set<String> = []
        var shortcuts: Set<KeyboardShortcut> = []
        self.hotkeys = hotkeys.compactMap { hotkey in
            let name = "the hotkey '\(hotkey.id)' of \(owner)"
            guard !hotkey.id.isEmpty, !ids.contains(hotkey.id) else {
                programmingError(
                    hotkey.id.isEmpty
                        ? "a hotkey of \(owner) has an empty identifier; it is left out"
                        : "\(owner) has two hotkeys with the identifier '\(hotkey.id)'; only the first is kept"
                )
                return nil
            }
            guard let shortcut = hotkey.shortcut.checked(for: name, takesKeyFirst: true) else {
                return nil
            }
            guard !menuShortcuts.contains(shortcut.platformEquivalent) else {
                programmingError(
                    "\(name) has the shortcut '\(shortcut.text)', which an item of the menu bar already has on this "
                        + "platform; it is left out"
                )
                return nil
            }
            guard shortcuts.insert(shortcut.platformEquivalent).inserted else {
                programmingError(
                    "\(name) has the shortcut '\(shortcut.text)', which another hotkey already has on this platform; "
                        + "it is left out"
                )
                return nil
            }
            ids.insert(hotkey.id)
            return ResolvedHotkey(
                number: identities.id(for: [hotkey.id]),
                id: hotkey.id,
                description: hotkey.description,
                shortcut: shortcut,
                action: hotkey.action
            )
        }
    }

    /// The hotkey with `number`, or `nil` if there's none.
    func hotkey(_ number: MenuItemID) -> ResolvedHotkey? {
        hotkeys.first { $0.number == number }
    }

    /// The hotkey with the same shortcut as `shortcut` on this platform, or `nil` if there's none.
    func hotkey(with shortcut: KeyboardShortcut) -> ResolvedHotkey? {
        hotkeys.first { $0.shortcut.platformEquivalent == shortcut.platformEquivalent }
    }
}
