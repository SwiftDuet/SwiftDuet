@testable import SwiftDuet
import AppKit
import Foundation
import Testing

/// A key-down event, as AppKit gives it.
private func keyDown(_ characters: String, modifiers: NSEvent.ModifierFlags = .command) throws -> NSEvent {
    try #require(NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: modifiers,
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: false,
        keyCode: 0
    ))
}

/// A window with a menu bar of its own, whose Save item follows ``isModified``.
private final class MenuWindow: Window {
    var isModified = false
    var saves = 0
    var updatesWhileReading = false

    override var page: any Page {
        LiteralPage(html: "<!doctype html><p>menus</p>")
    }

    init() {
        super.init(title: "Menus")
    }

    override var menuBar: MenuBar? {
        if updatesWhileReading {
            updateMenuBar()
        }
        return MenuBar {
            Menu.application
            Menu("&File") {
                MenuItem("&Save", shortcut: "s") { self.saves += 1 }
                    .enabled(isModified)
            }
            Menu.edit
            Menu.window
        }
    }
}

/// The menu bars as AppKit shows them.
@MainActor
@Suite(.serialized)
struct AppKitMenuTests {
    /// AppKit validates and chooses items only once the application object exists.
    init() {
        _ = NSApplication.shared
    }

    /// A renderer showing a menu bar.
    private func render(_ bar: MenuBar, identities: MenuItemIdentities = MenuItemIdentities()) -> MenuBarRenderer {
        let renderer = MenuBarRenderer()
        renderer.update(ResolvedMenuBar(bar, identities: identities, owner: "Test"))
        return renderer
    }

    @Test func itemsHaveTheirTitlesShortcutsAndStates() throws {
        let renderer = render(MenuBar {
            Menu.application
            Menu("&File") {
                MenuItem("Save &As…", shortcut: KeyboardShortcut("s", modifiers: [.command, .shift])) {
                }
                MenuItem("&Grid") {
                }
                .checked(true)
                MenuItem("&Print") {
                }
                .enabled(false)
                MenuItem.separator
                MenuItem("&Forward", shortcut: KeyboardShortcut(.forwardDelete, modifiers: [.command])) {
                }
            }
        })
        let menu = renderer.menu
        #expect(menu.items.map(\.title) == [PlatformApplication.name, "File"])
        let file = try #require(menu.items[1].submenu)
        file.update()
        #expect(file.items.map(\.title) == ["Save As…", "Grid", "Print", "", "Forward"])
        #expect(file.items[0].keyEquivalent == "s")
        #expect(file.items[0].keyEquivalentModifierMask == [.command, .shift])
        #expect(file.items[1].state == .on)
        #expect(file.items[0].isEnabled)
        #expect(!file.items[2].isEnabled)
        #expect(file.items[3].isSeparatorItem)
        #expect(file.items[4].keyEquivalent == String(Character(UnicodeScalar(UInt32(NSDeleteFunctionKey))!)))
    }

    @Test func standardItemsSendTheirActionsAlongTheResponderChain() throws {
        let renderer = render(.standard)
        let application = try #require(renderer.menu.items.first?.submenu)
        let quit = try #require(application.items.last)
        #expect(quit.action == #selector(NSApplication.terminate(_:)))
        #expect(quit.target == nil)
        #expect(quit.keyEquivalent == "q")
        let edit = try #require(renderer.menu.items.first { $0.title == "Edit" }?.submenu)
        #expect(edit.items.first { $0.title == "Copy" }?.action == #selector(NSText.copy(_:)))
        #expect(renderer.windowsMenu === renderer.menu.items.last?.submenu)
        #expect(renderer.servicesMenu === application.items.first { $0.title == "Services" }?.submenu)
        #expect(renderer.helpMenu == nil)

        let disabled = render(MenuBar {
            Menu("&Edit") {
                MenuItem.paste.enabled(false)
            }
        })
        #expect(disabled.menu.items[0].submenu?.items[0].action == nil)
    }

    @Test func submenusInsideMenusAndTheirItemsAreEnabled() throws {
        let identities = MenuItemIdentities()
        func bar(checked: Int) -> MenuBar {
            MenuBar {
                Menu("&Tools") {
                    MenuItem("&Lasso") {
                    }
                    Menu("&Stroke") {
                        for width in [1, 2, 4] {
                            MenuItem("\(width) px") {
                            }
                            .checked(width == checked)
                        }
                    }
                }
            }
        }
        let renderer = render(bar(checked: 2), identities: identities)
        // Once again, as when the state changes, so the items are changed in place.
        renderer.update(ResolvedMenuBar(bar(checked: 4), identities: identities, owner: "Test"))
        let tools = try #require(renderer.menu.items[0].submenu)
        tools.update()
        let item = try #require(tools.items.last)
        #expect(item.isEnabled)
        let stroke = try #require(item.submenu)
        stroke.update()
        #expect(stroke.items.map(\.isEnabled) == [true, true, true])
        #expect(stroke.items.map(\.state) == [.off, .off, .on])
    }

    @Test func disabledMenusCantBeOpened() throws {
        let identities = MenuItemIdentities()
        func bar(isEnabled: Bool) -> MenuBar {
            MenuBar {
                Menu("&Tools") {
                    MenuItem("&Lasso") {
                    }
                    Menu("&Stroke") {
                        MenuItem("1 px") {
                        }
                    }
                    .enabled(isEnabled)
                }
                Menu("&View") {
                    MenuItem("&Zoom") {
                    }
                }
                .enabled(isEnabled)
            }
        }
        let renderer = render(bar(isEnabled: false), identities: identities)
        let tools = try #require(renderer.menu.items[0].submenu)
        tools.update()
        #expect(tools.items.map(\.isEnabled) == [true, false])
        #expect(renderer.menu.items.map(\.isEnabled) == [true, false])
        let stroke = try #require(tools.items[1].submenu)
        stroke.update()
        #expect(!stroke.items[0].isEnabled)

        renderer.update(ResolvedMenuBar(bar(isEnabled: true), identities: identities, owner: "Test"))
        tools.update()
        stroke.update()
        #expect(tools.items.map(\.isEnabled) == [true, true])
        #expect(stroke.items[0].isEnabled)
        #expect(renderer.menu.items.map(\.isEnabled) == [true, true])
    }

    @Test func choosingAnItemRunsItsAction() throws {
        var chosen = 0
        let renderer = render(MenuBar {
            Menu("&File") {
                MenuItem("&New") { chosen += 1 }
            }
        })
        let file = try #require(renderer.menu.items[0].submenu)
        file.performActionForItem(at: 0)
        #expect(chosen == 1)
    }

    @Test func updatesChangeTheItemsInPlace() throws {
        let identities = MenuItemIdentities()
        func bar(isModified: Bool, extra: Bool) -> MenuBar {
            MenuBar {
                Menu("&File") {
                    if extra {
                        MenuItem("&New") {
                        }
                    }
                    MenuItem("&Save") {
                    }
                    .enabled(isModified)
                    .checked(isModified)
                    MenuItem.separator
                    MenuItem.close
                }
                Menu.help {
                    MenuItem("Guide") {
                    }
                }
            }
        }
        let renderer = render(bar(isModified: false, extra: false), identities: identities)
        let file = try #require(renderer.menu.items[0].submenu)
        let save = file.items[0]
        let close = file.items[2]

        renderer.update(ResolvedMenuBar(bar(isModified: true, extra: true), identities: identities, owner: "Test"))
        #expect(renderer.menu.items[0].submenu === file)
        #expect(file.items.map(\.title) == ["New", "Save", "", "Close"])
        #expect(file.items[1] === save)
        #expect(file.items[3] === close)
        #expect(save.state == .on)
        file.update()
        #expect(save.isEnabled)
        #expect(renderer.helpMenu === renderer.menu.items[1].submenu)

        renderer.update(ResolvedMenuBar(bar(isModified: false, extra: false), identities: identities, owner: "Test"))
        #expect(file.items.map(\.title) == ["Save", "", "Close"])
        #expect(file.items[0] === save)
        #expect(save.state == .off)

        renderer.update(nil)
        #expect(renderer.menu.items.isEmpty)
        #expect(renderer.helpMenu == nil)
    }

    @Test func eventsPressTheShortcuts() throws {
        let save = KeyboardShortcut("s", modifiers: [.command, .shift])
        #expect(try save.isPressed(by: keyDown("S", modifiers: [.command, .shift])))
        #expect(try !save.isPressed(by: keyDown("s", modifiers: [.command])))
        #expect(try KeyboardShortcut(.delete).isPressed(by: keyDown("\u{7F}")))
        // A character that the keyboard types with Shift is pressed with it.
        #expect(try KeyboardShortcut("?").isPressed(by: keyDown("?", modifiers: [.command, .shift])))
        #expect(try !KeyboardShortcut("a").isPressed(by: keyDown("a", modifiers: [.command, .shift])))
        // The keys of their own type the same with Shift, which is then another shortcut.
        let shifted: [(KeyboardShortcut, String)] = [
            (KeyboardShortcut(.leftArrow), String(UnicodeScalar(UInt16(NSLeftArrowFunctionKey))!)),
            (KeyboardShortcut(.tab), "\t"),
            (KeyboardShortcut(.return), "\r"),
            (KeyboardShortcut(.space), " "),
            (KeyboardShortcut(.delete), "\u{7F}"),
            (KeyboardShortcut(.function(5), modifiers: []), String(UnicodeScalar(UInt16(NSF5FunctionKey))!)),
        ]
        for (shortcut, characters) in shifted {
            let modifiers = shortcut.appKitKeyEquivalent.modifiers
            #expect(try shortcut.isPressed(by: keyDown(characters, modifiers: modifiers)))
            #expect(try !shortcut.isPressed(by: keyDown(characters, modifiers: modifiers.union(.shift))))
        }
    }

    @Test func shortcutsReachTheMenuBeforeThePage() throws {
        var saves = 0
        var isEnabled = true
        let identities = MenuItemIdentities()
        func bar() -> MenuBar {
            MenuBar {
                Menu("&File") {
                    MenuItem("&Save", shortcut: "s") { saves += 1 }
                        .enabled(isEnabled)
                }
                Menu.edit
            }
        }
        let renderer = render(bar(), identities: identities)
        #expect(try renderer.performShortcutFirst(keyDown("s")))
        #expect(saves == 1)
        // The editing items leave their keys to the page.
        #expect(try !renderer.performShortcutFirst(keyDown("c")))
        #expect(try !renderer.performShortcutFirst(keyDown("x", modifiers: .control)))

        isEnabled = false
        renderer.update(ResolvedMenuBar(bar(), identities: identities, owner: "Test"))
        // A disabled item leaves its key to the page too.
        #expect(try !renderer.performShortcutFirst(keyDown("s")))
        #expect(saves == 1)
    }

    @Test func theMainWindowShowsItsOwnMenuBar() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let platform = Desktop.shared.platform
        platform.setMenuBar(ResolvedMenuBar(.standard, identities: MenuItemIdentities(), owner: "the application"))
        #expect(NSApp.mainMenu === platform.menuBar.menu)

        let window = MenuWindow()
        Desktop.shared.attach(window)
        let native = try #require(window.native)
        let own = try #require(native.menuBar)
        native.windowDidBecomeMain(Notification(name: NSWindow.didBecomeMainNotification, object: native.window))
        #expect(NSApp.mainMenu === own.menu)
        #expect(NSApp.windowsMenu === own.windowsMenu)
        #expect(platform.shownMenuBar === own)

        // The page's shortcut goes to the window's menu bar, and only while the item is enabled.
        #expect(try !platform.performShortcutFirst(keyDown("s")))
        #expect(window.saves == 0)
        window.isModified = true
        window.updateMenuBar()
        #expect(native.menuBar === own)
        #expect(try native.webView.webView.performKeyEquivalent(with: keyDown("s")))
        #expect(window.saves == 1)

        native.windowDidResignMain(Notification(name: NSWindow.didResignMainNotification, object: native.window))
        #expect(NSApp.mainMenu === platform.menuBar.menu)

        native.windowDidBecomeMain(Notification(name: NSWindow.didBecomeMainNotification, object: native.window))
        window.close()
        #expect(NSApp.mainMenu === platform.menuBar.menu)
        #expect(platform.shownMenuBar === platform.menuBar)
    }

    @Test func updatingTheMenuBarWhileItIsReadIsAProgrammingError() {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = MenuWindow()
        Desktop.shared.attach(window)
        defer { window.close() }
        let errors = ProgrammingErrorRecorder()
        window.updatesWhileReading = true
        ProgrammingErrors.$recorder.withValue(errors) {
            window.updateMenuBar()
        }
        #expect(errors.messages == ["MenuWindow.updateMenuBar() was called while its menuBar was being read"])
        #expect(window.native?.menuBar != nil)
    }
}
