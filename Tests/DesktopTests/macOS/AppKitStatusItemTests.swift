@testable import SwiftDuet
import AppKit
import Foundation
import Testing

/// The bytes of a PNG image, of a size in pixels.
private func png(width: Int, height: Int) throws -> Data {
    let representation = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: width,
        pixelsHigh: height,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ))
    return try #require(representation.representation(using: .png, properties: [:]))
}

/// A status item whose icon, tool tip and menu are set by the test.
@MainActor
private final class SettableStatusItem: StatusItem {
    var appKitIcon = StatusItemIcon.appleSFSymbol("cloud").appKit
    var tip: String? = "Syncing"
    var items: [MenuItem]? = [MenuItem("&Pause") {
    }, .separator, .quit]

    override var icon: StatusItemIcon {
        .init(appKit: appKitIcon)
    }

    override var toolTip: String? {
        tip
    }

    override var menu: Menu? {
        items.map { Menu("", items: $0) }
    }
}

/// A window of a status item's, which counts its loads.
@MainActor
private final class PanelWindow: Window {
    private(set) var loads = 0

    override var page: any Page {
        LiteralPage(html: "<!doctype html><p>panel</p>")
    }

    init() {
        super.init(title: "Panel", size: Size(width: 240, height: 120))
    }

    override func didLoad() {
        loads += 1
        super.didLoad()
    }
}

/// A status item whose window and menu are set by the test.
@MainActor
private final class WindowStatusItem: StatusItem {
    var panel: Window? = PanelWindow()
    var hasMenu = true
    var keepsLoaded = true
    var opensMenu = true

    override var icon: StatusItemIcon {
        .appleSFSymbol("cloud")
    }

    override var window: Window? {
        panel
    }

    override var menu: Menu? {
        hasMenu ? Menu { MenuItem.quit } : nil
    }

    override var keepsWindowLoaded: Bool {
        keepsLoaded
    }

    override var opensMenuOnClick: Bool {
        opensMenu
    }
}

/// Waits until a condition holds, or 10 seconds pass.
@MainActor
private func wait(until condition: () -> Bool) async throws {
    let deadline = Date.now.addingTimeInterval(10)
    while !condition(), Date.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// The status items as AppKit shows them.
@MainActor
@Suite(.serialized)
struct AppKitStatusItemTests {
    /// AppKit's menu bar needs the application object.
    init() {
        _ = Desktop.shared
    }

    @Test func theItemHasItsIconToolTipAndMenu() throws {
        let item = SettableStatusItem()
        Desktop.shared.attach(item)
        defer {
            Desktop.shared.detach(item)
        }
        let statusItem = try #require(item.native?.statusItem)
        let button = try #require(statusItem.button)
        #expect(statusItem.isVisible)
        #expect(button.image?.isTemplate == true)
        #expect(button.toolTip == "Syncing")
        #expect(button.image?.accessibilityDescription == "Syncing")
        let menu = try #require(statusItem.menu)
        #expect(menu.items.map(\.title) == ["Pause", "", "Quit \(PlatformApplication.name)"])
        #expect(menu.items[2].action == #selector(NSApplication.terminate(_:)))

        // Changed in place, and without a menu, a click opens none.
        let image = button.image
        item.tip = "Paused"
        item.items = [MenuItem("&Resume") {
        }, .separator, .quit]
        item.update()
        #expect(button.image === image)
        #expect(button.toolTip == "Paused")
        #expect(statusItem.menu === menu)
        #expect(menu.items.map(\.title) == ["Resume", "", "Quit \(PlatformApplication.name)"])
        item.items = nil
        item.update()
        #expect(statusItem.menu == nil)
    }

    @Test func aPNGIconHasTheSizeOfItsScale() throws {
        let image = try #require(NativeStatusItem.image(
            StatusItemIcon.png(png(width: 36, height: 32)).appKit { $0.isTemplate = false }.appKit,
            ownerName: "Test"
        ))
        #expect(image.size == NSSize(width: 18, height: 16))
        #expect(!image.isTemplate)
        let single = try #require(NativeStatusItem.image(
            StatusItemIcon.png(png(width: 16, height: 16)).appKit { $0.scale = 1 }.appKit,
            ownerName: "Test"
        ))
        #expect(single.size == NSSize(width: 16, height: 16))
        #expect(single.isTemplate)
    }

    @Test func anIconWithImagesForEachAppearanceIsNoTemplate() throws {
        let icon = try StatusItemIcon.png(
            png(width: 32, height: 32),
            light: png(width: 32, height: 32),
            dark: png(width: 36, height: 36)
        ).appKit
        let image = try #require(NativeStatusItem.image(icon, ownerName: "Test"))
        #expect(!image.isTemplate)
        #expect(image.size == NSSize(width: 16, height: 16))
    }

    @Test func anIconMacOSCantDrawIsAProgrammingError() throws {
        let errors = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(errors) {
            let symbol = StatusItemIcon.appleSFSymbol("no.such.symbol.anywhere").appKit
            #expect(NativeStatusItem.image(symbol, ownerName: "Test") == nil)
            #expect(NativeStatusItem.image(StatusItemIcon.png(Data("<svg/>".utf8)).appKit, ownerName: "Test") == nil)
            let scaled = StatusItemIcon.png(Data([0x89, 0x50, 0x4E, 0x47])).appKit { $0.scale = 0 }.appKit
            #expect(NativeStatusItem.image(scaled, ownerName: "Test") == nil)
            let infinite = StatusItemIcon.png(Data([0x89, 0x50, 0x4E, 0x47])).appKit { $0.scale = .infinity }.appKit
            #expect(NativeStatusItem.image(infinite, ownerName: "Test") == nil)
        }
        #expect(errors.messages == [
            "Test has the icon 'no.such.symbol.anywhere', which isn't a symbol of SF Symbols",
            "Test has an icon whose bytes aren't a PNG image",
            "Test has an icon whose scale, 0.0, isn't a finite number greater than 0",
            "Test has an icon whose scale, inf, isn't a finite number greater than 0",
        ])
    }

    @Test func anItemWithoutAnImageTakesNoRoom() throws {
        let item = SettableStatusItem()
        item.appKitIcon = StatusItemIcon.appleSFSymbol("no.such.symbol.anywhere").appKit
        let errors = ProgrammingErrorRecorder()
        try ProgrammingErrors.$recorder.withValue(errors) {
            Desktop.shared.attach(item)
            defer {
                Desktop.shared.detach(item)
            }
            let statusItem = try #require(item.native?.statusItem)
            #expect(!statusItem.isVisible)
            item.appKitIcon = StatusItemIcon.appleSFSymbol("cloud").appKit
            item.update()
            #expect(statusItem.isVisible)
            item.appKitIcon = AppKitStatusItemIcon()
            item.update()
            #expect(!statusItem.isVisible)
        }
        #expect(errors.messages.count == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func theWindowIsAttachedHiddenAndShownInAPopover() async throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let item = WindowStatusItem()
        let panel = try #require(item.panel as? PanelWindow)
        Desktop.shared.attach(item)
        defer {
            Desktop.shared.detach(item)
        }
        #expect(panel.isAttached)
        #expect(panel.statusItem === item)
        let statusItem = try #require(item.native?.statusItem)
        // The button decides, so that a click shows the window and a secondary click opens the menu.
        #expect(statusItem.menu == nil)
        #expect(statusItem.button?.action != nil)

        try await wait { panel.loads == 1 }
        #expect(panel.loads == 1)
        #expect(!panel.isVisible)
        #expect(panel.native?.window.isVisible == false)

        item.toggleWindow()
        #expect(panel.isVisible)
        #expect(panel.size == Size(width: 240, height: 120))
        panel.size = Size(width: 300, height: 200)
        #expect(panel.size == Size(width: 300, height: 200))
        // The window of its own is never shown.
        #expect(panel.native?.window.isVisible == false)
        item.toggleWindow()
        #expect(!panel.isVisible)

        // Closed, the next click attaches it again.
        panel.close()
        #expect(!panel.isAttached)
        item.toggleWindow()
        #expect(panel.isAttached)
        #expect(panel.isVisible)
        panel.hide()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPopoverThatAppKitClosesClosesAWindowThatIsntKeptLoaded() async throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let item = WindowStatusItem()
        item.keepsLoaded = false
        let panel = try #require(item.panel as? PanelWindow)
        Desktop.shared.attach(item)
        defer {
            Desktop.shared.detach(item)
        }
        item.toggleWindow()
        try await wait { panel.isVisible }
        #expect(panel.isVisible)

        // As AppKit tells the delegate when it closes a transient popover on a click elsewhere, without the window's
        // hide(). Told directly, since a popover that another suite opens at the same time can keep this one from
        // showing, and then from closing.
        let native = try #require(panel.native)
        native.popoverDidClose(Notification(name: NSPopover.didCloseNotification))
        try await wait { !panel.isAttached }
        #expect(!panel.isAttached)
        #expect(item.shownWindow === panel)
    }

    @Test func aStatusItemsWindowNeverTerminatesTheApplication() throws {
        let item = WindowStatusItem()
        let panel = try #require(item.panel)
        Desktop.shared.attach(item)
        defer {
            Desktop.shared.detach(item)
        }
        #expect(!Desktop.isLast(panel, remaining: []))
        let other = PanelWindow()
        #expect(Desktop.isLast(other, remaining: [panel]))
    }

    @Test func anotherWindowClosesTheFirstAndDetachingClosesIt() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let item = WindowStatusItem()
        let first = try #require(item.panel)
        Desktop.shared.attach(item)
        let second = PanelWindow()
        item.panel = second
        item.update()
        #expect(!first.isAttached)
        #expect(first.statusItem == nil)
        #expect(second.isAttached)
        #expect(second.statusItem === item)

        // Without a window or a menu, the click goes to didClick().
        item.panel = nil
        item.hasMenu = false
        item.update()
        #expect(!second.isAttached)
        #expect(item.native?.statusItem.menu == nil)
        #expect(item.native?.statusItem.button?.action != nil)

        item.panel = first
        item.update()
        #expect(first.isAttached)
        Desktop.shared.detach(item)
        #expect(!first.isAttached)
        #expect(first.statusItem == nil)
    }

    @Test func anItemWithAMenuAndNoWindowTakesTheClickOnlyIfItSaysSo() throws {
        let item = WindowStatusItem()
        item.panel = nil
        Desktop.shared.attach(item)
        defer {
            Desktop.shared.detach(item)
        }
        let statusItem = try #require(item.native?.statusItem)
        #expect(statusItem.menu != nil)
        #expect(statusItem.button?.action == nil)

        // The button decides: the primary click goes to didClick(), the secondary opens the menu.
        item.opensMenu = false
        item.update()
        #expect(statusItem.menu == nil)
        #expect(statusItem.button?.action != nil)

        item.opensMenu = true
        item.update()
        #expect(statusItem.menu != nil)
        #expect(statusItem.button?.action == nil)
    }

    @Test func anItemWithAWindowTakesTheClickWhateverItSays() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let item = WindowStatusItem()
        item.opensMenu = true
        Desktop.shared.attach(item)
        defer {
            Desktop.shared.detach(item)
        }
        let statusItem = try #require(item.native?.statusItem)
        #expect(statusItem.menu == nil)
        #expect(statusItem.button?.action != nil)
    }

    @Test func anAttachedWindowIsAProgrammingError() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = PanelWindow()
        Desktop.shared.attach(window)
        defer {
            window.close()
        }
        let item = WindowStatusItem()
        item.panel = window
        let errors = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(errors) {
            Desktop.shared.attach(item)
        }
        defer {
            Desktop.shared.detach(item)
        }
        #expect(errors.messages == [
            "WindowStatusItem gave the window PanelWindow, which is attached or another status item's",
        ])
        #expect(window.statusItem == nil)
        #expect(item.native?.statusItem.menu != nil)
    }
}
