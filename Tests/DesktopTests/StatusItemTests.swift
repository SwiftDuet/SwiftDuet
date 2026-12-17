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

/// A window that runs a closure when it closes.
@MainActor
private final class ClosingWindow: Window {
    var onClose: (() -> Void)?

    override var page: any Page {
        LiteralPage(html: "<!doctype html><p>panel</p>")
    }

    override func didClose() {
        onClose?()
    }
}

/// A status item with an icon for every platform and a window set by the test.
@MainActor
private final class PanelStatusItem: StatusItem {
    var panel: Window?

    override var icon: StatusItemIcon {
        everyPlatformIcon
    }

    override var window: Window? {
        panel
    }
}

extension ScreenTests {
    /// The status items, as the core attaches them.
    @MainActor
    @Suite(.serialized)
    struct StatusItemTests {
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

        @Test func aWindowThatDetachesAnotherItemWhenItClosesDetachesTheRightOne() {
            Desktop.shared.terminatesAfterLastWindowClosed = false
            let earlier = TestStatusItem()
            let item = PanelStatusItem()
            let panel = ClosingWindow()
            item.panel = panel
            panel.onClose = { Desktop.shared.detach(earlier) }
            Desktop.shared.attach(earlier)
            Desktop.shared.attach(item)
            let later = TestStatusItem()
            Desktop.shared.attach(later)
            defer {
                Desktop.shared.detach(later)
            }

            Desktop.shared.detach(item)
            #expect(!item.isAttached)
            #expect(!earlier.isAttached)
            #expect(later.isAttached)
            #expect(!Desktop.shared.statusItems.contains { $0 === item || $0 === earlier })
            #expect(Desktop.shared.statusItems.contains { $0 === later })
        }

        @Test func aWindowThatUpdatesItsItemWhenItClosesLeavesTheNewOne() {
            Desktop.shared.terminatesAfterLastWindowClosed = false
            let item = PanelStatusItem()
            let first = ClosingWindow()
            let second = ClosingWindow()
            item.panel = first
            Desktop.shared.attach(item)
            defer {
                Desktop.shared.detach(item)
            }
            first.onClose = { item.update() }
            item.panel = second
            let errors = ProgrammingErrorRecorder()
            ProgrammingErrors.$recorder.withValue(errors) {
                item.update()
            }
            #expect(errors.messages.isEmpty)
            #expect(!first.isAttached)
            #expect(first.statusItem == nil)
            #expect(second.isAttached)
            #expect(second.statusItem === item)
            #expect(item.shownWindow === second)
        }

        @Test func aWindowThatDetachesItsItemWhenItClosesLeavesNoWindow() {
            Desktop.shared.terminatesAfterLastWindowClosed = false
            let item = PanelStatusItem()
            let first = ClosingWindow()
            let second = ClosingWindow()
            item.panel = first
            Desktop.shared.attach(item)
            first.onClose = { Desktop.shared.detach(item) }
            item.panel = second
            let errors = ProgrammingErrorRecorder()
            ProgrammingErrors.$recorder.withValue(errors) {
                item.update()
            }
            #expect(errors.messages.isEmpty)
            #expect(!item.isAttached)
            #expect(!first.isAttached)
            #expect(!second.isAttached)
            #expect(second.statusItem == nil)
            #expect(item.shownWindow == nil)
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
    }
}
