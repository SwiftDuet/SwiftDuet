@testable import SwiftDuet
import Foundation
import Testing

/// An icon with an image for every platform.
private let everyPlatformIcon = StatusItemIcon.png(Data([0x89, 0x50, 0x4E, 0x47]))
    .appleSFSymbol("cloud")
    .gtk { $0.themeName = "weather-overcast-symbolic" }

/// A status item whose icon, menu and reads follow its properties.
@MainActor
private final class TestStatusItem: StatusItem {
    var hasIcon = true
    var isPaused = false
    var pauses = 0
    var updatesWhileReading = false

    override var icon: StatusItemIcon {
        if updatesWhileReading {
            update()
        }
        return hasIcon ? everyPlatformIcon : StatusItemIcon()
    }

    override var toolTip: String? {
        isPaused ? "Paused" : "Syncing"
    }

    override var menu: Menu? {
        Menu {
            MenuItem(isPaused ? "&Resume" : "&Pause") {
                self.pauses += 1
            }
            MenuItem.separator
            Menu("&More") {
                MenuItem("&Log") {
                }
            }
        }
    }
}

/// The status items, as the core attaches them and resolves their menus.
@MainActor
@Suite(.serialized)
struct StatusItemTests {
    @Test func aPNGIconHasAnImageForEachPlatform() {
        let any = Data([1])
        let light = Data([2])
        let icon = StatusItemIcon.png(any, light: light)
        #expect(icon.appKit.image == .png(any))
        #expect(icon.appKit.lightImage == .png(light))
        #expect(icon.appKit.darkImage == nil)
        #expect(!icon.appKit.isTemplate)
        #expect(icon.win32.image == .png(any))
        #expect(icon.win32.lightImage == .png(light))
        #expect(icon.win32.darkImage == nil)
        #expect(icon.gtk.png == any)
        #expect(StatusItemIcon.png(any).appKit.isTemplate)
        #expect(StatusItemIcon().appKit.image == nil && StatusItemIcon().win32.image == nil)
    }

    @Test func theLastImageGivenToApplesPlatformsWins() {
        let png = Data([1])
        let symbolLast = StatusItemIcon.png(png, dark: png).appleSFSymbol("cloud")
        #expect(symbolLast.appKit.image == .sfSymbol("cloud"))
        #expect(symbolLast.appKit.darkImage == nil)
        #expect(symbolLast.appKit.isTemplate)
        #expect(symbolLast.win32.image == .png(png))
        #expect(symbolLast.win32.darkImage == .png(png))

        let pngLast = StatusItemIcon.appleSFSymbol("cloud").png(png)
        #expect(pngLast.appKit.image == .png(png))
        #expect(pngLast.win32.image == .png(png))
    }

    @Test func aPNGFileThatCantBeReadLeavesTheIconAsItWas() {
        let missing = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "no-such-icon-\(UUID()).png")
        let icon = StatusItemIcon.appleSFSymbol("cloud").png(missing)
        #expect(icon == StatusItemIcon.appleSFSymbol("cloud"))
    }

    @Test func aMenuOnItsOwnHasItsItemsAtTheTopLevel() {
        let menu = Menu {
            MenuItem("&Pause") {
            }
            MenuItem.separator
            Menu("&More") {
                MenuItem("&Log") {
                }
            }
            MenuItem.separator
        }
        #expect(menu.title.isEmpty)
        let resolved = ResolvedMenuBar(items: menu, identities: MenuItemIdentities(), owner: "Test")
        #expect(resolved.menus.map(\.plainTitle) == ["Pause", "", "More"])
        #expect(resolved.menus[1].isSeparator)
        #expect(resolved.menus[2].items.map(\.plainTitle) == ["Log"])

        let disabled = ResolvedMenuBar(items: menu.enabled(false), identities: MenuItemIdentities(), owner: "Test")
        #expect(disabled.menus.allSatisfy { $0.isSeparator || !$0.isEnabled })
    }

    @Test func theMenuRunsItsActionsAndKeepsItsIdentifiers() throws {
        let item = TestStatusItem()
        let identities = MenuItemIdentities()
        let first = try #require(item.menu.map { ResolvedMenuBar(items: $0, identities: identities, owner: "Test") })
        item.isPaused = true
        let second = try #require(item.menu.map { ResolvedMenuBar(items: $0, identities: identities, owner: "Test") })
        #expect(first.menus[0].id != second.menus[0].id)
        #expect(first.menus[2].id == second.menus[2].id)
        #expect(second.performAction(of: second.menus[0].id))
        #expect(item.pauses == 1)
    }

    @Test func desktopKeepsTheAttachedItems() {
        let item = TestStatusItem()
        #expect(!item.isAttached)
        Desktop.shared.attach(item)
        #expect(item.isAttached)
        #expect(Desktop.shared.statusItems.contains { $0 === item })

        let errors = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(errors) {
            Desktop.shared.attach(item)
        }
        #expect(errors.messages == ["TestStatusItem is already attached"])
        #expect(Desktop.shared.statusItems.count { $0 === item } == 1)

        Desktop.shared.detach(item)
        #expect(!item.isAttached)
        #expect(!Desktop.shared.statusItems.contains { $0 === item })
        // Detaching again does nothing, and an item can be attached again.
        Desktop.shared.detach(item)
        Desktop.shared.attach(item)
        #expect(item.isAttached)
        Desktop.shared.detach(item)
    }

    @Test func updatingWhileReadingIsAProgrammingError() {
        let item = TestStatusItem()
        Desktop.shared.attach(item)
        defer {
            Desktop.shared.detach(item)
        }
        let errors = ProgrammingErrorRecorder()
        item.updatesWhileReading = true
        ProgrammingErrors.$recorder.withValue(errors) {
            item.update()
        }
        #expect(errors.messages == ["TestStatusItem.update() was called while its properties were being read"])
    }

    @Test func aMissingIconIsReportedOnceUntilThereIsOne() {
        let item = TestStatusItem()
        item.hasIcon = false
        let errors = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(errors) {
            Desktop.shared.attach(item)
            item.update()
            item.hasIcon = true
            item.update()
            item.hasIcon = false
            item.update()
            Desktop.shared.detach(item)
        }
        #expect(errors.messages == Array(repeating: "TestStatusItem has no icon for this platform", count: 2))
    }

    @Test func updatingADetachedItemDoesNothing() {
        let item = TestStatusItem()
        item.hasIcon = false
        let errors = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(errors) {
            item.update()
        }
        #expect(errors.messages.isEmpty)
    }
}
