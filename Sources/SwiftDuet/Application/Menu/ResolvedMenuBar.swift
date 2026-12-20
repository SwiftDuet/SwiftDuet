// MARK: - MenuItemID

/// Session-scoped identifier (`1...0xEFFF`, matching Win32 `WM_COMMAND` bounds) tracking a menu item across updates.
///
/// Identifiers stay stable as long as an item's title and ancestor menu path remain unchanged, preventing stale delayed
/// selections from firing the wrong item after a menu update.
typealias MenuItemID = UInt16

// MARK: - ResolvedMenuItem

/// Platform-filtered menu item with a stable ``MenuItemID`` and validated shortcut.
struct ResolvedMenuItem: Sendable, Equatable {
    /// Item variant.
    enum Kind: Sendable, Equatable {
        /// Custom application action.
        case action
        /// Built-in system command.
        case standard(StandardMenuItem)
        /// Nested submenu with its resolved children and OS role.
        case submenu([ResolvedMenuItem], role: Menu.Role)
        /// Horizontal divider line.
        case separator
    }

    /// Assigned item identifier (`0` for separators).
    let id: MenuItemID
    /// Item variant.
    let kind: Kind
    /// Displayed label (`&` marks keyboard mnemonics).
    let title: String
    /// Validated keyboard shortcut, or `nil` if absent or rejected.
    fileprivate(set) var shortcut: KeyboardShortcut?
    /// Whether the item is enabled.
    let isEnabled: Bool
    /// Whether the item shows a checkmark.
    let isChecked: Bool

    /// Submenu children if this item is a submenu; otherwise `[]`.
    var items: [ResolvedMenuItem] {
        switch kind {
        case let .submenu(items, _):
            items
        default:
            []
        }
    }

    /// Whether this item is a separator.
    var isSeparator: Bool {
        switch kind {
        case .separator:
            true
        default:
            false
        }
    }

    /// Whether this item's shortcut is intercepted by the menu bar before reaching the web page (true for custom
    /// actions and non-editing standard items).
    var takesShortcutFirst: Bool {
        switch kind {
        case .action: true
        case let .standard(standard): !standard.isEditing
        case .submenu, .separator: false
        }
    }
}

// MARK: - ResolvedMenuBar

/// Platform-resolved snapshot of a ``MenuBar`` with unavailable items/roles removed, redundant separators collapsed,
/// identifiers assigned, and shortcuts validated.
struct ResolvedMenuBar: Sendable {
    /// Top-level menus (or top-level items when resolving a standalone menu such as a status item menu).
    let menus: [ResolvedMenuItem]
    /// Custom action closures keyed by item ID.
    private let actions: [MenuItemID: @MainActor () -> Void]
    /// Lookup map of all non-separator resolved items by ID.
    private let itemsByID: [MenuItemID: ResolvedMenuItem]

    /// Resolves `bar`, reusing prior identifiers from `identities` and stripping invalid/duplicate shortcuts after
    /// logging programming errors.
    ///
    /// - Parameters:
    ///   - bar: Source menu bar.
    ///   - identities: Owner-scoped identifier allocator.
    ///   - owner: Owner description used in error messages (window class name or `"the application"`).
    init(_ bar: MenuBar, identities: MenuItemIdentities, owner: String) {
        identities.beginResolution()
        var resolver = Resolver(identities: identities, owner: owner)
        menus = resolver.resolveMenus(bar.menus)
        actions = resolver.actions
        itemsByID = resolver.items
    }

    /// Resolves a standalone popup menu (such as a status item menu), promoting its items to top level and ignoring its
    /// title; invalid/duplicate shortcuts log programming errors and are omitted.
    ///
    /// - Parameters:
    ///   - menu: Standalone popup menu.
    ///   - identities: Owner-scoped identifier allocator.
    ///   - owner: Owner description used in error messages (status item class name).
    init(items menu: Menu, identities: MenuItemIdentities, owner: String) {
        identities.beginResolution()
        var resolver = Resolver(identities: identities, owner: owner)
        menus = resolver.resolveItemsOnTheirOwn(of: menu)
        actions = resolver.actions
        itemsByID = resolver.items
    }

    /// Looks up a resolved item by `id`, or returns `nil` if absent.
    func item(_ id: MenuItemID) -> ResolvedMenuItem? {
        itemsByID[id]
    }

    /// Executes the application action registered for `id`.
    ///
    /// - Returns: `true` if an action existed and ran.
    @MainActor
    @discardableResult
    func performAction(of id: MenuItemID) -> Bool {
        guard let action = actions[id] else {
            return false
        }
        action()
        return true
    }

    /// Does what the item `id` is for, when the user chooses it in a menu that the platform doesn't act on by itself,
    /// as AppKit does. Ignores disabled items, and stale identifiers if the menu has changed.
    ///
    /// - Parameters:
    ///   - id: The chosen item.
    ///   - perform: Performs a standard item other than Quit on the window or page it applies to. Does nothing by
    /// default, as in a status item's menu, which has neither.
    @MainActor
    func choose(_ id: MenuItemID, standard perform: @MainActor (StandardMenuItem) -> Void = { _ in }) {
        guard let item = item(id), item.isEnabled else {
            return
        }
        switch item.kind {
        case .action:
            performAction(of: id)
        case .standard(.quit):
            Desktop.shared.terminate()
        case let .standard(standard):
            perform(standard)
        case .submenu, .separator:
            break
        }
    }
}

// MARK: - Resolver

/// Walks a menu hierarchy to filter platform-supported items, validate shortcuts, and collect action closures.
private struct Resolver {
    /// Owner-scoped identifier allocator.
    let identities: MenuItemIdentities
    /// Owner label for diagnostic messages.
    let owner: String
    /// The shortcuts already given to an item, as the platform tells them apart: their
    /// ``KeyboardShortcut/platformEquivalent``.
    var shortcuts: Set<KeyboardShortcut> = []
    /// Collected action closures keyed by assigned ID.
    var actions: [MenuItemID: @MainActor () -> Void] = [:]
    /// All resolved non-separator items keyed by assigned ID.
    var items: [MenuItemID: ResolvedMenuItem] = [:]

    /// Resolves top-level menus, filtering unsupported roles and empty menus.
    mutating func resolveMenus(_ menus: [Menu]) -> [ResolvedMenuItem] {
        var occurrences: [String: Int] = [:]
        return menus.compactMap { menu in
            resolveSubmenu(menu, title: menu.title, isEnabled: menu.isEnabled, path: [], occurrences: &occurrences)
        }
    }

    /// Resolves a standalone menu's items directly at top level without its menu title.
    mutating func resolveItemsOnTheirOwn(of menu: Menu) -> [ResolvedMenuItem] {
        resolveItems(menu.items, isEnabled: menu.isEnabled, path: [])
    }

    /// Resolves a menu as a submenu entry, cascading disabled state down to all descendants so disabled menus also
    /// disable their shortcuts.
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

    /// Resolves a list of menu items, filtering unavailable platform items and collapsing leading, trailing, and
    /// adjacent separators; cascades disabled parent state.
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

    /// Resolves a selectable item with a stable ID and validated shortcut.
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

    /// Validates `shortcut`, logging a programming error and returning `nil` if invalid or duplicated.
    ///
    /// Menu-first shortcuts require a modifier key other than Shift (unless using a function key) so they never shadow
    /// normal typing or text navigation on the web page.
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

    /// Shared separator item instance.
    private static let separator = ResolvedMenuItem(
        id: 0,
        kind: .separator,
        title: "",
        shortcut: nil,
        isEnabled: true,
        isChecked: false
    )

    /// Returns a path component disambiguating repeated sibling titles.
    private static func key(of title: String, occurrences: inout [String: Int]) -> String {
        let occurrence = occurrences[title, default: 0]
        occurrences[title] = occurrence + 1
        return occurrence == 0 ? title : "\(title)\u{1E}\(occurrence)"
    }

    /// Formats a menu item path for diagnostic messages (for example, `"File › Save"`).
    private static func describe(_ path: [String]) -> String {
        path.map { ($0.split(separator: "\u{1E}").first.map(String.init) ?? $0).wmm }
            .joined(separator: " › ")
    }
}

// MARK: - MenuItemIdentities

/// Allocates stable ``MenuItemID`` values scoped to a window or the application.
///
/// An item keeps its identifier while its path of titles stays the same, so that a choice that arrives late finds the
/// same item, or none. New paths get identifiers that weren't used before; when there are none left, those of the items
/// that neither the resolution in course nor the one before shows are used again, so an item that is still shown, later
/// in the same menu bar, keeps its own.
final class MenuItemIdentities {
    /// Maximum assignable ID (`0xF000...` is reserved by Win32 for system commands).
    static let largest: MenuItemID = 0xEFFF

    /// Assigned IDs keyed by menu path.
    private var ids: [[String]: MenuItemID] = [:]
    /// The path of each identifier.
    private var paths: [MenuItemID: [String]] = [:]
    /// The identifiers given in the resolution in course.
    private var used: Set<MenuItemID> = []
    /// The identifiers given in the resolution before, whose items may still be shown, and chosen.
    private var shown: Set<MenuItemID> = []
    /// The next identifier to try.
    private var next: MenuItemID = 1
    /// Whether allocation has wrapped around ``largest``, requiring collision checks against active IDs.
    private var hasWrapped = false

    /// Begins a new menu bar resolution pass.
    func beginResolution() {
        shown = used
        used = []
    }

    /// Returns the existing ID for `path`, or allocates a new one.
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

    /// Clears all assigned IDs when the owner tears down its menu bar.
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
    /// Strips the first `&` mnemonic marker for display on macOS.
    ///
    /// ```swift
    /// "&Copy".wmm           // "Copy"
    /// "Select &All".wmm     // "Select All"
    /// ```
    ///
    /// Only the first `&` is removed, so literal ampersands must not precede the mnemonic on macOS.
    var wmm: String {
        guard let mark = firstIndex(of: "&") else {
            return self
        }
        var title = self
        title.remove(at: mark)
        return title
    }
}
