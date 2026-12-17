import AppKit

// MARK: - MenuBarRenderer

/// The `NSMenu` of a menu bar, the application's or a window's, which it changes in place each time it's given the menu
/// bar again.
///
/// An item keeps its `NSMenuItem` while its identifier stays the same, so a menu that is open, or the item that AppKit
/// is highlighting, isn't replaced. The application's items run their actions through a target of the renderer's, which
/// also says whether they're enabled; the standard items send their actions along the responder chain, as AppKit's own
/// do.
@MainActor
final class MenuBarRenderer {
    /// The menu bar, as `NSApp.mainMenu` takes it.
    let menu = NSMenu(title: "Main Menu")
    /// The menu in which AppKit lists the windows, or `nil` if the menu bar has none.
    private(set) var windowsMenu: NSMenu?
    /// The menu to which AppKit adds the field that searches the help, or `nil` if the menu bar has none.
    private(set) var helpMenu: NSMenu?
    /// The menu that AppKit fills with the system's services, or `nil` if the menu bar has none.
    private(set) var servicesMenu: NSMenu?
    /// The menu bar shown, or `nil` for an empty one.
    private(set) var bar: ResolvedMenuBar?
    /// The `NSMenuItem` of each identifier.
    private var nativeItems: [MenuItemID: NSMenuItem] = [:]
    /// Runs the actions of the application's items, and says whether they're enabled.
    private let target = MenuActionTarget()

    /// Creates an empty menu bar.
    init() {
        target.renderer = self
        // AppKit doesn't validate the menus along the menu bar, which are disabled by hand.
        menu.autoenablesItems = false
    }

    /// Changes the `NSMenu` to match a menu bar, or empties it for `nil`.
    func update(_ bar: ResolvedMenuBar?) {
        self.bar = bar
        windowsMenu = nil
        helpMenu = nil
        servicesMenu = nil
        var items: [MenuItemID: NSMenuItem] = [:]
        reconcile(menu, with: bar?.menus ?? [], into: &items)
        nativeItems = items
    }

    /// The `NSMenuItem` of an identifier, or `nil` if the menu bar has none.
    func nativeItem(_ id: MenuItemID) -> NSMenuItem? {
        nativeItems[id]
    }

    /// Chooses the item whose shortcut an event is, if it's one whose shortcut reaches the menu before the page.
    ///
    /// - Returns: Whether the item was chosen. It isn't if it's disabled, and then the page receives the key.
    func performShortcutFirst(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              let item = bar.flatMap({ Self.item(in: $0.menus, takingShortcutOf: event) }),
              let native = nativeItems[item.id],
              let menu = native.menu else {
            return false
        }
        // It validates the items: a standard item is enabled when something along the responder chain can do it.
        menu.update()
        guard native.isEnabled else {
            return false
        }
        menu.performActionForItem(at: menu.index(of: native))
        return true
    }

    /// Makes the items of `menu` those of `items`, in order, reusing the `NSMenuItem` of each identifier.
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
                // An item that moved within the menu is further on, where the items aren't settled yet.
                native.menu?.removeItem(native)
                menu.insertItem(native, at: index)
            }
            if native.submenu != nil {
                // AppKit opens a submenu by itself. NSMenu's own `submenuAction(_:)` would make the item enabled when
                // the submenu's items last were, so the target says it instead, from the menu bar.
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

    /// Gives an `NSMenuItem` what an item has.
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
            // Without an action, AppKit disables the item.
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

    /// The submenu of an `NSMenuItem`, which it's given if it has none.
    private func submenu(of native: NSMenuItem, titled title: String) -> NSMenu {
        if let submenu = native.submenu {
            submenu.title = title
            return submenu
        }
        let submenu = NSMenu(title: title)
        native.submenu = submenu
        return submenu
    }

    /// The item among `items`, or in their submenus, whose shortcut reaches the menu before the page and is the one
    /// that an event presses, or `nil` if there's none.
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

/// The target of the application's items: it runs their actions, and says whether they're enabled.
@MainActor
private final class MenuActionTarget: NSObject, NSMenuItemValidation {
    /// The menu bar whose items these are.
    weak var renderer: MenuBarRenderer?

    /// Runs the action of the item chosen.
    @objc(chooseMenuItem:)
    func choose(_ sender: NSMenuItem) {
        renderer?.bar?.performAction(of: MenuItemID(truncatingIfNeeded: sender.tag))
    }

    /// Does nothing: AppKit opens the submenu of the item by itself.
    @objc(openSubmenu:)
    func openSubmenu(_ sender: NSMenuItem) {
    }

    /// Whether the user can choose an item, or open its submenu.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        renderer?.bar?.item(MenuItemID(truncatingIfNeeded: menuItem.tag))?.isEnabled ?? false
    }
}

// MARK: - KeyboardShortcut + NSEvent

extension KeyboardShortcut {
    /// Whether a key event presses the shortcut.
    ///
    /// Shift doesn't need to be in the shortcut of a character that the keyboard types with it, such as `?`. It does in
    /// that of a letter, which Shift only capitalises, and of a key of its own, such as an arrow, Tab, Return, Space or
    /// ⌫, which types the same with Shift and without it: ⌘⇧← isn't ⌘←.
    func isPressed(by event: NSEvent) -> Bool {
        guard var pressed = event.charactersIgnoringModifiers?.lowercased(), !pressed.isEmpty else {
            return false
        }
        // The key ⌫ types the delete character, and AppKit's key equivalents write it as a backspace.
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
