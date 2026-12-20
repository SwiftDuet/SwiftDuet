@testable import SwiftDuet
import Foundation
import Testing

/// Resolves a menu bar with identifiers of its own, recording its programming errors.
@MainActor
private func resolve(
    _ bar: MenuBar,
    identities: MenuItemIdentities = MenuItemIdentities(),
    errors: ProgrammingErrorRecorder = ProgrammingErrorRecorder()
) -> ResolvedMenuBar {
    ProgrammingErrors.$recorder.withValue(errors) {
        ResolvedMenuBar(bar, identities: identities, owner: "TestWindow")
    }
}

/// The plain titles of some items, with "—" for separators.
private func titles(_ items: [ResolvedMenuItem]) -> [String] {
    items.map { $0.isSeparator ? "—" : $0.title.wmm }
}

/// The titles of some items, with "—" for separators.
private func titles(_ items: [MenuItem]) -> [String] {
    items.map { $0.isSeparator ? "—" : $0.title }
}

/// A delegate that keeps every default.
@MainActor
private final class DefaultDelegate: DesktopDelegate {
}

/// The menu bars, the menus and their items, as the core resolves them for the platform.
@MainActor
struct MenuTests {
    @Test func buildersTakeConditionsLoopsAndSubmenus() {
        let isEditing = true
        let menu = Menu("&View") {
            MenuItem("Zoom &In", shortcut: "=") {
            }
            if isEditing {
                MenuItem("&Inspector") {
                }
            }
            else {
                MenuItem("&Preview") {
                }
            }
            MenuItem.separator
            Menu("&Layout") {
                for name in ["Grid", "List"] {
                    MenuItem(name) {
                    }
                }
            }
            #if os(macOS)
                MenuItem.toggleFullScreen
            #endif
        }
        #if os(macOS)
            #expect(titles(menu.items) == ["Zoom &In", "&Inspector", "—", "&Layout", "Enter &Full Screen"])
        #else
            #expect(titles(menu.items) == ["Zoom &In", "&Inspector", "—", "&Layout"])
        #endif
        #expect(menu.items[3].submenu.map { titles($0.items) } == ["Grid", "List"])
        #expect(menu.items[0].shortcut == KeyboardShortcut("=", modifiers: .command))
    }

    @Test func modifiersReturnChangedCopies() {
        let item = MenuItem.copy.title("&Copiar").shortcut(nil).enabled(false).checked(true)
        #expect(item.title == "&Copiar")
        #expect(item.shortcut == nil)
        #expect(!item.isEnabled)
        #expect(item.isChecked)
        #expect(MenuItem.copy.isEnabled)
    }

    @Test func standardItemsFollowThePlatform() {
        #if os(macOS)
            #expect(MenuItem.quit.title == "&Quit \(PlatformApplication.name)")
            #expect(MenuItem.quit.shortcut == "q")
            #expect(MenuItem.redo.shortcut == KeyboardShortcut("z", modifiers: [.command, .shift]))
        #elseif os(Linux)
            #expect(MenuItem.quit.title == "&Quit")
            #expect(MenuItem.quit.shortcut == "q")
            #expect(MenuItem.redo.shortcut == KeyboardShortcut("z", modifiers: [.command, .shift]))
        #else
            #expect(MenuItem.quit.title == "E&xit")
            #expect(MenuItem.quit.shortcut == nil)
            #expect(MenuItem.redo.shortcut == "y")
        #endif
        #expect(MenuItem.copy.shortcut == "c")
    }

    @Test func theSettingsItemRunsItsActionWithThePlatformsTitle() throws {
        #if os(macOS)
            if #available(macOS 13, *) {
                #expect(MenuItem.settings {
                }.title == "&Settings…")
            }
            else {
                #expect(MenuItem.settings {
                }.title == "&Preferences…")
            }
        #elseif os(Linux)
            #expect(MenuItem.settings {
            }.title == "Pr&eferences")
        #else
            #expect(MenuItem.settings {
            }.title == "&Settings…")
        #endif
        #expect(MenuItem.settings {
        }.shortcut == ",")
        var opened = 0
        let bar = resolve(MenuBar {
            Menu("&Edit") {
                MenuItem.settings { opened += 1 }
            }
        })
        let item = try #require(bar.menus.first?.items.first)
        #expect(item.kind == .action)
        #expect(item.shortcut == ",")
        #expect(item.takesShortcutFirst)
        #expect(bar.performAction(of: item.id))
        #expect(opened == 1)
    }

    @Test func theStandardMenuBarHasWhatThePlatformHas() {
        let bar = resolve(.standard)
        #if os(macOS)
            #expect(titles(bar.menus) == [PlatformApplication.name, "File", "Edit", "Window"])
            #expect(titles(bar.menus[0].items) == [
                "About \(PlatformApplication.name)",
                "—",
                "Services",
                "—",
                "Hide \(PlatformApplication.name)",
                "Hide Others",
                "Show All",
                "—",
                "Quit \(PlatformApplication.name)",
            ])
            #expect(titles(bar.menus[3].items) == ["Minimize", "Zoom", "—", "Bring All to Front"])
        #else
            #expect(titles(bar.menus) == ["File", "Edit"])
        #endif
        #expect(titles(bar.menus.first { $0.title.wmm == "Edit" }?.items ?? []) == [
            "Undo",
            "Redo",
            "—",
            "Cut",
            "Copy",
            "Paste",
            "Delete",
            "Select All",
        ])
    }

    @Test func theDefaultMenuBarIsThePlatforms() {
        #if os(macOS)
            #expect(DefaultDelegate().menuBar?.menus.count == 4)
        #else
            #expect(DefaultDelegate().menuBar == nil)
        #endif
    }

    @Test func separatorsStayOnlyBetweenItems() {
        let bar = resolve(MenuBar {
            Menu("&File") {
                MenuItem.separator
                MenuItem("&New") {
                }
                MenuItem.separator
                MenuItem.separator
                Menu("&Empty") {
                    MenuItem.separator
                }
                MenuItem.separator
                MenuItem("&Open") {
                }
                MenuItem.separator
            }
        })
        #expect(titles(bar.menus[0].items) == ["New", "—", "Open"])
    }

    @Test func menusLeftWithoutItemsAreLeftOut() {
        let bar = resolve(MenuBar {
            Menu("&Nothing") {
            }
            Menu("&Separators") {
                MenuItem.separator
            }
            Menu("&File") {
                MenuItem("&New") {
                }
            }
        })
        #expect(titles(bar.menus) == ["File"])
    }

    @Test func disabledMenusDisableTheirItems() {
        let bar = resolve(MenuBar {
            Menu("&File") {
                MenuItem("&New", shortcut: "n") {
                }
                Menu("&Stroke") {
                    MenuItem("1 px") {
                    }
                    Menu("&More") {
                        MenuItem("16 px") {
                        }
                    }
                }
                .enabled(false)
                MenuItem(submenu: Menu("&Recent") {
                    MenuItem("a.png") {
                    }
                })
                .enabled(false)
            }
            Menu("&Edit") {
                MenuItem.copy
            }
            .enabled(false)
        })
        let file = bar.menus[0]
        #expect(file.isEnabled)
        #expect(file.items.map(\.isEnabled) == [true, false, false])
        let stroke = file.items[1]
        #expect(stroke.items.map(\.isEnabled) == [false, false])
        #expect(stroke.items[1].items.map(\.isEnabled) == [false])
        #expect(file.items[2].items.map(\.isEnabled) == [false])
        #expect(!bar.menus[1].isEnabled)
        #expect(bar.menus[1].items.map(\.isEnabled) == [false])
        #expect(Menu("&View") {
        }.enabled(false).isEnabled == false)
    }

    @Test func macOSLeavesOutTheFirstAmpersandTheMnemonics() {
        #expect("&Copy".wmm == "Copy")
        #expect("Save &As…".wmm == "Save As…")
        #expect("Mac&Cheese & Fries".wmm == "MacCheese & Fries")
        #expect("Plain".wmm == "Plain")
        #expect("".wmm == "")
    }

    @Test func itemsKeepTheirIdentifiersWhileTheirTitlesStay() throws {
        let identities = MenuItemIdentities()
        func bar(undo: String, extra: Bool) -> MenuBar {
            MenuBar {
                Menu("&Edit") {
                    if extra {
                        MenuItem("&First") {
                        }
                    }
                    MenuItem(undo) {
                    }
                    MenuItem("&Redo") {
                    }
                    MenuItem("&Redo") {
                    }
                }
            }
        }
        let first = resolve(bar(undo: "Undo Typing", extra: false), identities: identities)
        let second = resolve(bar(undo: "Undo Typing", extra: true), identities: identities)
        let third = resolve(bar(undo: "Undo Drawing", extra: false), identities: identities)

        let firstItems = first.menus[0].items
        let secondItems = second.menus[0].items
        let thirdItems = third.menus[0].items
        #expect(first.menus[0].id == second.menus[0].id)
        // The item added doesn't move the others' identifiers.
        #expect(firstItems[0].id == secondItems[1].id)
        #expect(firstItems[1].id == secondItems[2].id)
        #expect(firstItems[2].id == secondItems[3].id)
        // Items with the same title tell apart by their order.
        #expect(firstItems[1].id != firstItems[2].id)
        // A title that changed is another item.
        #expect(thirdItems[0].id != firstItems[0].id)
        #expect(third.item(secondItems[0].id) == nil)
        #expect(Set([first.menus[0].id] + firstItems.map(\.id)).count == 4)
    }

    @Test func actionsRunByIdentifier() throws {
        var chosen: [String] = []
        let bar = resolve(MenuBar {
            Menu("&File") {
                MenuItem("&New") { chosen.append("new") }
                MenuItem.close
            }
        })
        let items = bar.menus[0].items
        #expect(bar.performAction(of: items[0].id))
        #expect(chosen == ["new"])
        // Standard items and unknown identifiers have no action.
        #expect(!bar.performAction(of: items[1].id))
        #expect(!bar.performAction(of: 0xEFFF))
        #expect(chosen == ["new"])
    }

    @Test func choosingAnItemDoesWhatItIsFor() {
        var chosen: [String] = []
        let bar = resolve(MenuBar {
            Menu("&File") {
                MenuItem("&New") { chosen.append("new") }
                MenuItem("&Old") { chosen.append("old") }.enabled(false)
                MenuItem.close
                Menu("&Recent") {
                    MenuItem("a.png") { chosen.append("a.png") }
                }
            }
        })
        let items = bar.menus[0].items
        for id in items.map(\.id) + items[3].items.map(\.id) + [0xEFFF] {
            bar.choose(id) { chosen.append("\($0)") }
        }
        // The disabled item, the submenu and the unknown identifier do nothing.
        #expect(chosen == ["new", "close", "a.png"])
        // Without a window or a page, as in a status item's menu, a standard item does nothing either.
        bar.choose(items[2].id)
        #expect(chosen.count == 3)
    }

    @Test func controlStandsForCommandOnWindowsAndLinux() {
        #expect(KeyboardShortcut("s", modifiers: [.control]).withControlForCommand == "s")
        #expect(KeyboardShortcut(.forwardDelete, modifiers: [.command, .control, .shift]).withControlForCommand
            == KeyboardShortcut(.delete, modifiers: [.command, .shift]))
        let option = KeyboardShortcut("s", modifiers: [.option])
        #expect(option.withControlForCommand == option)
    }

    @Test func identifiersThatRunOutAreUsedAgainForTheItemsNoLongerShown() {
        let identities = MenuItemIdentities()
        identities.beginResolution()
        for number in 1 ... Int(MenuItemIdentities.largest) {
            _ = identities.id(for: ["\(number)"])
        }
        identities.beginResolution()
        #expect(identities.id(for: ["1"]) == 1)
        #expect(identities.id(for: ["3"]) == 3)
        // Every identifier was given, so those of the items that this resolution didn't show are used again.
        #expect(identities.id(for: ["new"]) == 2)
        #expect(identities.id(for: ["newer"]) == 4)
        #expect(identities.id(for: ["3"]) == 3)
    }

    @Test func itemsStillShownKeepTheirIdentifiersWhenTheyRunOut() {
        let identities = MenuItemIdentities()
        let largest = Int(MenuItemIdentities.largest)
        identities.beginResolution()
        for number in 1 ... largest {
            _ = identities.id(for: ["\(number)"])
        }
        identities.beginResolution()
        #expect(identities.id(for: ["10"]) == 10)
        #expect(identities.id(for: ["\(largest)"]) == MenuItemIdentities.largest)
        // A new item before them doesn't take the identifiers of the items after it that were shown.
        identities.beginResolution()
        let new = identities.id(for: ["new"])
        #expect(identities.id(for: ["10"]) == 10)
        #expect(identities.id(for: ["\(largest)"]) == MenuItemIdentities.largest)
        #expect(new != 10 && new != MenuItemIdentities.largest)
        // Many new items never take one that an item of the same resolution has, going round past the largest.
        for round in 0 ..< 3 {
            identities.beginResolution()
            var given: Set<MenuItemID> = [identities.id(for: ["10"]), identities.id(for: ["\(largest)"])]
            var repeated = 0
            for number in 0 ..< largest / 2 {
                if !given.insert(identities.id(for: ["\(round) \(number)"])).inserted {
                    repeated += 1
                }
            }
            #expect(repeated == 0)
            #expect(given.contains(10) && given.contains(MenuItemIdentities.largest))
        }
    }

    @Test func shortcutsThatThePlatformDoesntTellApartAreTheSame() throws {
        #if os(macOS)
            let pairs: [(KeyboardShortcut, KeyboardShortcut)] = [
                (KeyboardShortcut(.delete), KeyboardShortcut(.backspace)),
            ]
            let different = [KeyboardShortcut("s"), KeyboardShortcut("s", modifiers: .control)]
        #else
            let pairs: [(KeyboardShortcut, KeyboardShortcut)] = [
                (KeyboardShortcut("s"), KeyboardShortcut("s", modifiers: .control)),
                (KeyboardShortcut("s"), KeyboardShortcut("s", modifiers: [.command, .control])),
                (KeyboardShortcut(.delete), KeyboardShortcut(.forwardDelete)),
            ]
            let different = [KeyboardShortcut(.delete), KeyboardShortcut(.backspace)]
        #endif
        for (first, second) in pairs {
            let errors = ProgrammingErrorRecorder()
            let bar = resolve(MenuBar {
                Menu("&File") {
                    MenuItem("&One", shortcut: first) {
                    }
                    MenuItem("&Two", shortcut: second) {
                    }
                }
            }, errors: errors)
            #expect(bar.menus[0].items.map(\.shortcut) == [first, nil])
            #expect(errors.messages.count == 1)
        }
        let errors = ProgrammingErrorRecorder()
        let bar = resolve(MenuBar {
            Menu("&File") {
                MenuItem("&One", shortcut: different[0]) {
                }
                MenuItem("&Two", shortcut: different[1]) {
                }
            }
        }, errors: errors)
        #expect(bar.menus[0].items.map(\.shortcut) == different)
        #expect(errors.messages.isEmpty)
    }

    @Test func shortcutsAreChecked() throws {
        let errors = ProgrammingErrorRecorder()
        let bar = resolve(MenuBar {
            Menu("&File") {
                MenuItem("&Save", shortcut: "S") {
                }
                MenuItem("&Bare", shortcut: KeyboardShortcut("b", modifiers: [.shift])) {
                }
                MenuItem("&Play", shortcut: KeyboardShortcut(.space, modifiers: [])) {
                }
                MenuItem("&Space", shortcut: KeyboardShortcut(" ")) {
                }
                MenuItem("&Far", shortcut: KeyboardShortcut(.function(13), modifiers: [])) {
                }
                MenuItem("&Reload", shortcut: KeyboardShortcut(.function(5), modifiers: [])) {
                }
                MenuItem("&Again", shortcut: KeyboardShortcut("s", modifiers: .command)) {
                }
                MenuItem.delete.shortcut(KeyboardShortcut(.delete, modifiers: []))
            }
        }, errors: errors)
        let shortcuts = bar.menus[0].items.map(\.shortcut)
        #expect(shortcuts == [
            KeyboardShortcut("s", modifiers: .command),
            nil,
            nil,
            nil,
            nil,
            KeyboardShortcut(.function(5), modifiers: []),
            nil,
            // An editing item's key reaches the page first, so it needs no modifier.
            KeyboardShortcut(.delete, modifiers: []),
        ])
        let messages = errors.messages
        #expect(messages.count == 6)
        #expect(messages[0].contains("'File › Save' of TestWindow"))
        #expect(messages[0].contains("in uppercase"))
        #expect(messages[1].contains("take the key from the page"))
        #expect(messages[2].contains("take the key from the page"))
        #expect(messages[3].contains("isn't a key"))
        #expect(messages[4].contains("F1 to F12"))
        #expect(messages[5].contains("already has"))
    }

    @Test func detachedWindowsReadTheirMenuBarWhenAttached() {
        final class CountingWindow: Window {
            var reads = 0

            override var page: any Page {
                LiteralPage(html: "")
            }

            override var menuBar: MenuBar? {
                reads += 1
                return nil
            }
        }
        let window = CountingWindow()
        window.updateMenuBar()
        #expect(window.reads == 0)
    }

    @Test func onlyTheShortcutsOfEditingItemsReachThePageFirst() {
        let bar = resolve(MenuBar {
            Menu("&File") {
                MenuItem("&New", shortcut: "n") {
                }
                MenuItem.close
                MenuItem.copy
                Menu("&More") {
                    MenuItem("&Item") {
                    }
                }
            }
        })
        let items = bar.menus[0].items
        #expect(items.map(\.takesShortcutFirst) == [true, true, false, false])
    }
}
