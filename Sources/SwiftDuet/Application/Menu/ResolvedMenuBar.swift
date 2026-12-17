// MARK: - MenuItemID

/// Identifies an item of a menu bar while its owner shows it, from 1 to 0xEFFF, which a Win32 `WM_COMMAND` carries.
///
/// An item keeps its identifier while its title and those of the menus around it stay the same, so that a choice that
/// arrives after the menu bar changed finds the same item, or none.
typealias MenuItemID = UInt16

// MARK: - ResolvedMenuItem

/// An item of a menu bar as the platform draws it: only what the platform has, with its identifier and a checked
/// shortcut.
struct ResolvedMenuItem: Sendable, Equatable {
    /// What the item is.
    enum Kind: Sendable, Equatable {
        /// An item of the application's, which runs its action.
        case action
        /// A standard item, which does what the system does.
        case standard(StandardMenuItem)
        /// A menu, with its items and what the system knows it as.
        case submenu([ResolvedMenuItem], role: Menu.Role)
        /// A line between items.
        case separator
    }

    /// The identifier; 0 for a separator.
    let id: MenuItemID
    /// What the item is.
    let kind: Kind
    /// The text shown, in which `&` marks the mnemonic.
    let title: String
    /// The key that chooses the item, checked, or `nil` for none.
    fileprivate(set) var shortcut: KeyboardShortcut?
    /// Whether the user can choose the item.
    let isEnabled: Bool
    /// Whether the item has a check mark.
    let isChecked: Bool

    /// The items of a submenu; none for the other items.
    var items: [ResolvedMenuItem] {
        switch kind {
        case let .submenu(items, _):
            items
        default:
            []
        }
    }

    /// Whether the item is a separator.
    var isSeparator: Bool {
        switch kind {
        case .separator:
            true
        default:
            false
        }
    }

    /// Whether the item's shortcut reaches the menu before the page: those of the application's items, and of the
    /// standard items that don't edit the page.
    var takesShortcutFirst: Bool {
        switch kind {
        case .action: true
        case let .standard(standard): !standard.isEditing
        case .submenu, .separator: false
        }
    }
}

// MARK: - ResolvedMenuBar

/// A ``MenuBar`` as the platform draws it: the menus and items that the platform has, without the separators that
/// aren't needed, with an identifier for each item, and with their shortcuts checked.
struct ResolvedMenuBar: Sendable {
    /// The menus, each an item with a submenu; for a menu shown on its own, its items.
    let menus: [ResolvedMenuItem]
    /// The actions of the application's items.
    private let actions: [MenuItemID: @MainActor () -> Void]
    /// Every item that has an identifier.
    private let itemsByID: [MenuItemID: ResolvedMenuItem]

    /// Resolves a menu bar, with the identifiers its owner gave its items before.
    ///
    /// The programming errors of its shortcuts are reported here, and those shortcuts are left out.
    ///
    /// - Parameters:
    ///   - bar: The menu bar.
    ///   - identities: The identifiers of the owner's items.
    ///   - owner: The owner, for messages: the window's class name, or "the application".
    init(_ bar: MenuBar, identities: MenuItemIdentities, owner: String) {
        identities.beginResolution()
        var resolver = Resolver(identities: identities, owner: owner)
        menus = resolver.resolveMenus(bar.menus)
        actions = resolver.actions
        itemsByID = resolver.items
    }

    /// Resolves a menu shown on its own, such as a status item's, whose items take the place of the menus of a menu
    /// bar; its title isn't shown.
    ///
    /// The programming errors of its shortcuts are reported here, and those shortcuts are left out.
    ///
    /// - Parameters:
    ///   - menu: The menu.
    ///   - identities: The identifiers of the owner's items.
    ///   - owner: The owner, for messages: the status item's class name.
    init(items menu: Menu, identities: MenuItemIdentities, owner: String) {
        identities.beginResolution()
        var resolver = Resolver(identities: identities, owner: owner)
        menus = resolver.resolveItemsOnTheirOwn(of: menu)
        actions = resolver.actions
        itemsByID = resolver.items
    }

    /// The item with an identifier, or `nil` if the menu bar has none.
    func item(_ id: MenuItemID) -> ResolvedMenuItem? {
        itemsByID[id]
    }

    /// Runs the action of the application's item with an identifier.
    ///
    /// - Returns: Whether the menu bar has such an item.
    @MainActor
    @discardableResult
    func performAction(of id: MenuItemID) -> Bool {
        guard let action = actions[id] else {
            return false
        }
        action()
        return true
    }
}

// MARK: - Resolver

/// Resolves the menus and items of a menu bar, keeping what the whole bar needs: the shortcuts seen, the actions and
/// the items.
private struct Resolver {
    /// The identifiers of the owner's items.
    let identities: MenuItemIdentities
    /// The owner, for messages.
    let owner: String
    /// The shortcuts already given to an item, as the platform tells them apart: their
    /// ``KeyboardShortcut/platformEquivalent``.
    var shortcuts: Set<KeyboardShortcut> = []
    /// The actions of the application's items.
    var actions: [MenuItemID: @MainActor () -> Void] = [:]
    /// Every item that has an identifier.
    var items: [MenuItemID: ResolvedMenuItem] = [:]

    /// Resolves the menus of the bar, leaving out those that the platform doesn't show and those left empty.
    mutating func resolveMenus(_ menus: [Menu]) -> [ResolvedMenuItem] {
        var occurrences: [String: Int] = [:]
        return menus.compactMap { menu in
            resolveSubmenu(menu, title: menu.title, isEnabled: menu.isEnabled, path: [], occurrences: &occurrences)
        }
    }

    /// Resolves the items of a menu shown on its own, at the top level, without its title.
    mutating func resolveItemsOnTheirOwn(of menu: Menu) -> [ResolvedMenuItem] {
        resolveItems(menu.items, isEnabled: menu.isEnabled, path: [])
    }

    /// Resolves a menu as an item of its parent, or `nil` if it's left out. The items of a menu that is disabled are
    /// disabled too, so that their shortcuts don't work either.
    private mutating func resolveSubmenu(
        _ menu: Menu,
        title: String,
        isEnabled: Bool,
        path: [String],
        occurrences: inout [String: Int]
    ) -> ResolvedMenuItem? {
        guard menu.role.platformIsShown else {
            return nil
        }
        let key = Self.key(of: title, occurrences: &occurrences)
        let itemPath = path + [key]
        let children = resolveItems(menu.items, isEnabled: isEnabled, path: itemPath)
        guard !children.isEmpty else {
            return nil
        }
        let item = ResolvedMenuItem(
            id: identities.id(for: itemPath),
            kind: .submenu(children, role: menu.role),
            title: title,
            shortcut: nil,
            isEnabled: isEnabled,
            isChecked: false
        )
        items[item.id] = item
        return item
    }

    /// Resolves the items of a menu, leaving out those that the platform doesn't have and the separators that aren't
    /// needed. In a menu that is disabled, every item is.
    private mutating func resolveItems(
        _ menuItems: [MenuItem],
        isEnabled isMenuEnabled: Bool,
        path: [String]
    ) -> [ResolvedMenuItem] {
        var occurrences: [String: Int] = [:]
        var resolved: [ResolvedMenuItem] = []
        for item in menuItems {
            switch item.content {
            case .separator:
                // Only between two items.
                if let last = resolved.last, !last.isSeparator {
                    resolved.append(Self.separator)
                }
            case let .submenu(menu):
                let submenu = resolveSubmenu(
                    menu,
                    title: item.title,
                    isEnabled: isMenuEnabled && item.isEnabled,
                    path: path,
                    occurrences: &occurrences
                )
                if let submenu {
                    resolved.append(submenu)
                }
            case let .standard(standard):
                guard standard.platformIsAvailable else {
                    continue
                }
                resolved.append(resolveItem(
                    item,
                    kind: .standard(standard),
                    isEnabled: isMenuEnabled && item.isEnabled,
                    path: path,
                    occurrences: &occurrences
                ))
            case let .action(action):
                let resolvedItem = resolveItem(
                    item,
                    kind: .action,
                    isEnabled: isMenuEnabled && item.isEnabled,
                    path: path,
                    occurrences: &occurrences
                )
                actions[resolvedItem.id] = action
                resolved.append(resolvedItem)
            }
        }
        if resolved.last?.isSeparator == true {
            resolved.removeLast()
        }
        return resolved
    }

    /// Resolves an item that is chosen, with its identifier and its checked shortcut.
    private mutating func resolveItem(
        _ item: MenuItem,
        kind: ResolvedMenuItem.Kind,
        isEnabled: Bool,
        path: [String],
        occurrences: inout [String: Int]
    ) -> ResolvedMenuItem {
        let itemPath = path + [Self.key(of: item.title, occurrences: &occurrences)]
        var resolved = ResolvedMenuItem(
            id: identities.id(for: itemPath),
            kind: kind,
            title: item.title,
            shortcut: nil,
            isEnabled: isEnabled,
            isChecked: item.isChecked
        )
        resolved.shortcut = checked(item.shortcut, of: itemPath, takesKeyFirst: resolved.takesShortcutFirst)
        items[resolved.id] = resolved
        return resolved
    }

    /// The shortcut, if it's valid and no other item has it. Otherwise, a programming error, and `nil`.
    ///
    /// A shortcut that reaches the menu before the page needs a modifier other than Shift, unless it's a function key,
    /// so that it doesn't take from the page the keys that type and edit.
    private mutating func checked(
        _ shortcut: KeyboardShortcut?,
        of path: [String],
        takesKeyFirst: Bool
    ) -> KeyboardShortcut? {
        guard var shortcut else {
            return nil
        }
        let item = "the menu item '\(Self.describe(path))' of \(owner)"
        switch shortcut.key {
        case let .character(character):
            if character.isUppercase, let lowercase = String(character).lowercased().first {
                programmingError(
                    "\(item) has the shortcut '\(shortcut.text)', in uppercase: write letters in lowercase, and add "
                        + ".shift to the modifiers"
                )
                shortcut = KeyboardShortcut(lowercase, modifiers: shortcut.modifiers)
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
        default:
            break
        }
        let isFunctionKey = switch shortcut.key {
        case .function:
            true
        default:
            false
        }
        if takesKeyFirst, !isFunctionKey, shortcut.modifiers.isDisjoint(with: [.command, .control, .option]) {
            programmingError(
                "\(item) has the shortcut '\(shortcut.text)', which would take the key from the page: add .command, "
                    + ".control or .option; it is left out"
            )
            return nil
        }
        guard shortcuts.insert(shortcut.platformEquivalent).inserted else {
            programmingError(
                "\(item) has the shortcut '\(shortcut.text)', which another item of the menu bar already has on this "
                    + "platform; it is left out"
            )
            return nil
        }
        return shortcut
    }

    /// A separator.
    private static let separator = ResolvedMenuItem(
        id: 0,
        kind: .separator,
        title: "",
        shortcut: nil,
        isEnabled: true,
        isChecked: false
    )

    /// What identifies an item among those of its menu: its title, and how many before it have the same.
    private static func key(of title: String, occurrences: inout [String: Int]) -> String {
        let occurrence = occurrences[title, default: 0]
        occurrences[title] = occurrence + 1
        return occurrence == 0 ? title : "\(title)\u{1E}\(occurrence)"
    }

    /// The titles of a path, for messages, such as "File › Save".
    private static func describe(_ path: [String]) -> String {
        path.map { ($0.split(separator: "\u{1E}").first.map(String.init) ?? $0).wmm }
            .joined(separator: " › ")
    }
}

// MARK: - MenuItemIdentities

/// The identifiers that an owner, a window or the application, gave the items of its menu bar.
///
/// An item keeps its identifier while its path of titles stays the same, so that a choice that arrives late finds the
/// same item, or none. New paths get identifiers that weren't used before; when there are none left, those of the items
/// that neither the resolution in course nor the one before shows are used again, so an item that is still shown, later
/// in the same menu bar, keeps its own.
final class MenuItemIdentities {
    /// The largest identifier. Win32 keeps those from 0xF000 for its own commands.
    static let largest: MenuItemID = 0xEFFF

    /// The identifier of each path.
    private var ids: [[String]: MenuItemID] = [:]
    /// The path of each identifier.
    private var paths: [MenuItemID: [String]] = [:]
    /// The identifiers given in the resolution in course.
    private var used: Set<MenuItemID> = []
    /// The identifiers given in the resolution before, whose items may still be shown, and chosen.
    private var shown: Set<MenuItemID> = []
    /// The next identifier to try.
    private var next: MenuItemID = 1
    /// Whether every identifier was given once, so that the next ones must be checked.
    private var hasWrapped = false

    /// Starts a resolution of the menu bar.
    func beginResolution() {
        shown = used
        used = []
    }

    /// The identifier of the item with a path of titles, which is new if the path is.
    func id(for path: [String]) -> MenuItemID {
        if let id = ids[path] {
            used.insert(id)
            return id
        }
        let id = allocate()
        if let previous = paths[id] {
            ids[previous] = nil
        }
        ids[path] = id
        paths[id] = path
        used.insert(id)
        return id
    }

    /// Forgets every identifier, when the owner no longer shows its menu bar.
    func reset() {
        ids = [:]
        paths = [:]
        used = []
        shown = []
        next = 1
        hasWrapped = false
    }

    /// An identifier that no item of this resolution has, and none of the one before if there's one left; its path, if
    /// it had one, is forgotten by ``id(for:)``.
    private func allocate() -> MenuItemID {
        if !hasWrapped {
            if next <= Self.largest {
                defer {
                    next += 1
                }
                return next
            }
            hasWrapped = true
        }
        if let id = firstIdentifier(where: { !used.contains($0) && !shown.contains($0) })
            ?? firstIdentifier(where: { !used.contains($0) }) {
            return id
        }
        programmingError("a menu bar has more than \(Self.largest) items")
        return Self.largest
    }

    /// The first identifier from `next`, going round to 1 after ``largest``, that satisfies `isFree`, after which
    /// `next` is left; `nil` if none does.
    private func firstIdentifier(where isFree: (MenuItemID) -> Bool) -> MenuItemID? {
        for _ in 0 ..< Int(Self.largest) {
            if next > Self.largest || next < 1 {
                next = 1
            }
            let id = next
            next += 1
            if isFree(id) {
                return id
            }
        }
        return nil
    }
}

// MARK: - String + wmm

extension String {
    /// The title without its menu mnemonic, as macOS shows it: without its first `&`, which marks the mnemonic on
    /// Windows and Linux.
    ///
    /// ```swift
    /// "&Copy".wmm           // "Copy"
    /// "Select &All".wmm     // "Select All"
    /// ```
    ///
    /// Only the first `&` is left out, so on macOS a title can't have an `&` of its own before its mnemonic.
    var wmm: String {
        guard let mark = firstIndex(of: "&") else {
            return self
        }
        var title = self
        title.remove(at: mark)
        return title
    }
}
