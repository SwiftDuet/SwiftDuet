import AppKit

// MARK: - MenuBarRenderer

/// Builds and diffs an AppKit `NSMenu` for an application or window menu bar, updating items in place across updates.
///
/// Reusing `NSMenuItem` instances for unchanged identifiers avoids disrupting open or highlighted menus during updates.
/// Application-defined items route through an internal target that also handles validation, whereas standard items send
/// selectors down the AppKit responder chain.
@MainActor
final class MenuBarRenderer {
    /// Root `NSMenu` suitable for `NSApp.mainMenu`.
    let menu = NSMenu(title: "Main Menu")
    /// Window menu registered with AppKit (`NSApp.windowsMenu`), if present.
    private(set) var windowsMenu: NSMenu?
    /// Help menu registered with AppKit (`NSApp.helpMenu`), if present.
    private(set) var helpMenu: NSMenu?
    /// Services submenu registered with AppKit (`NSApp.servicesMenu`), if present.
    private(set) var servicesMenu: NSMenu?
    /// Currently rendered menu bar, or `nil` when empty.
    private(set) var bar: ResolvedMenuBar?
    /// Existing `NSMenuItem` instances keyed by item ID for incremental reconciliation.
    private var nativeItems: [MenuItemID: NSMenuItem] = [:]
    /// Target object that dispatches application item actions and validates enabled state.
    private let target = MenuActionTarget()

    /// Creates an empty menu bar renderer.
    init() {
        target.renderer = self
        // AppKit skips auto-validation on top-level menu bar items, so they are enabled/disabled manually.
        menu.autoenablesItems = false
    }

    /// Reconciles the native `NSMenu` hierarchy with `bar`, or clears it when `nil`.
    func update(_ bar: ResolvedMenuBar?) {
        self.bar = bar
        windowsMenu = nil
        helpMenu = nil
        servicesMenu = nil
        var items: [MenuItemID: NSMenuItem] = [:]
        reconcile(menu, with: bar?.menus ?? [], into: &items)
        nativeItems = items
    }

    /// Returns the `NSMenuItem` for `id`, or `nil` if absent.
    func nativeItem(_ id: MenuItemID) -> NSMenuItem? {
        nativeItems[id]
    }

    /// Invokes a menu-first shortcut matching `event` before the web page handles it.
    ///
    /// - Returns: `true` if the item was enabled and invoked; `false` otherwise so the web page receives the key event.
    func performShortcutFirst(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              let item = bar.flatMap({ Self.item(in: $0.menus, takingShortcutOf: event) }),
              let native = nativeItems[item.id],
              let menu = native.menu else {
            return false
        }
        // Re-validate so standard items reflect the current responder chain before checking isEnabled.
        menu.update()
        guard native.isEnabled else {
            return false
        }
        menu.performActionForItem(at: menu.index(of: native))
        return true
    }

    /// Reconciles `menu` in place to match `items`, reusing existing `NSMenuItem` instances by identifier.
    private func reconcile(
        _ menu: NSMenu,
        with items: [ResolvedMenuItem],
        into natives: inout [MenuItemID: NSMenuItem]
    ) {
        for (index, item) in items.enumerated() {
            let native: NSMenuItem
            if item.isSeparator {
                let current = index < menu.numberOfItems ? menu.item(at: index) : nil
                native = current?.isSeparatorItem == true ? current! : .separator()
            }
            else {
                native = nativeItems[item.id] ?? NSMenuItem()
                configure(native, as: item, into: &natives)
                natives[item.id] = native
            }
            if index >= menu.numberOfItems || menu.item(at: index) !== native {
                // Remove from any previous position before inserting at the updated index.
                native.menu?.removeItem(native)
                menu.insertItem(native, at: index)
            }
            if native.submenu != nil {
                // NSMenu's default submenuAction(_:) enables a submenu whenever any child was enabled; override the
                // target/action so validation comes from the menu bar item itself.
                native.target = target
                native.action = #selector(MenuActionTarget.openSubmenu(_:))
            }
            if !menu.autoenablesItems {
                native.isEnabled = item.isEnabled
            }
        }
        while menu.numberOfItems > items.count {
            menu.removeItem(at: items.count)
        }
    }

    /// Configures `native` to reflect the properties and action of `item`.
    private func configure(
        _ native: NSMenuItem,
        as item: ResolvedMenuItem,
        into natives: inout [MenuItemID: NSMenuItem]
    ) {
        native.title = item.title.wmm
        native.tag = Int(item.id)
        native.state = item.isChecked ? .on : .off
        let equivalent = item.shortcut?.appKitKeyEquivalent ?? (key: "", modifiers: [])
        native.keyEquivalent = equivalent.key
        native.keyEquivalentModifierMask = equivalent.modifiers
        switch item.kind {
        case .action:
            native.submenu = nil
            native.target = target
            native.action = #selector(MenuActionTarget.choose(_:))
        case .standard(.services):
            servicesMenu = submenu(of: native, titled: item.title.wmm)
        case let .standard(standard):
            native.submenu = nil
            // Standard items without an action are automatically disabled by AppKit.
            native.target = nil
            native.action = item.isEnabled ? standard.appKitAction : nil
        case let .submenu(children, role):
            let submenu = submenu(of: native, titled: item.title.wmm)
            reconcile(submenu, with: children, into: &natives)
            switch role {
            case .window: windowsMenu = submenu
            case .help: helpMenu = submenu
            case .ordinary, .application: break
            }
        case .separator:
            break
        }
    }

    /// Returns the existing submenu for `native`, or creates and assigns one with `title`.
    private func submenu(of native: NSMenuItem, titled title: String) -> NSMenu {
        if let submenu = native.submenu {
            submenu.title = title
            return submenu
        }
        let submenu = NSMenu(title: title)
        native.submenu = submenu
        return submenu
    }

    /// Finds the first menu-first item in `items` (or its submenus) whose shortcut matches `event`.
    private static func item(in items: [ResolvedMenuItem], takingShortcutOf event: NSEvent) -> ResolvedMenuItem? {
        for item in items {
            if !item.items.isEmpty, let found = Self.item(in: item.items, takingShortcutOf: event) {
                return found
            }
            if item.takesShortcutFirst, let shortcut = item.shortcut, shortcut.isPressed(by: event) {
                return item
            }
        }
        return nil
    }
}

// MARK: - MenuActionTarget

/// Target handling invocation and validation for application-defined menu items.
@MainActor
private final class MenuActionTarget: NSObject, NSMenuItemValidation {
    /// Owning renderer.
    weak var renderer: MenuBarRenderer?

    /// Executes the application action for the clicked menu item.
    @objc(chooseMenuItem:)
    func choose(_ sender: NSMenuItem) {
        renderer?.bar?.performAction(of: MenuItemID(truncatingIfNeeded: sender.tag))
    }

    /// Dummy selector so top-level submenu items participate in `NSMenuItemValidation`.
    @objc(openSubmenu:)
    func openSubmenu(_ sender: NSMenuItem) {
    }

    /// Returns whether `menuItem` is currently enabled.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        renderer?.bar?.item(MenuItemID(truncatingIfNeeded: menuItem.tag))?.isEnabled ?? false
    }
}

// MARK: - KeyboardShortcut + NSEvent

extension KeyboardShortcut {
    /// Whether `event` triggers this shortcut.
    ///
    /// Shift doesn't need to be in the shortcut of a character that the keyboard types with it, such as `?`. It does in
    /// that of a letter, which Shift only capitalises, and of a key of its own, such as an arrow, Tab, Return, Space or
    /// ⌫, which types the same with Shift and without it: ⌘⇧← isn't ⌘←.
    func isPressed(by event: NSEvent) -> Bool {
        guard var pressed = event.charactersIgnoringModifiers?.lowercased(), !pressed.isEmpty else {
            return false
        }
        // Normalize the Delete key (U+007F) to Backspace (U+0008), matching AppKit's key equivalents.
        if pressed == "\u{7F}" {
            pressed = "\u{8}"
        }
        let equivalent = appKitKeyEquivalent
        guard equivalent.key.lowercased() == pressed else {
            return false
        }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == equivalent.modifiers {
            return true
        }
        guard case let .character(character) = key else {
            return false
        }
        let isLetter = character.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) }
        return !isLetter && flags == equivalent.modifiers.union(.shift)
    }
}
