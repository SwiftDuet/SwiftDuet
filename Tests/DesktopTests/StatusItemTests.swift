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

/// A window that counts its attachments, loads and closings.
@MainActor
private final class CountingWindow: Window {
    private(set) var attachments = 0
    private(set) var loads = 0
    private(set) var closings = 0

    override var page: any Page {
        LiteralPage(html: "<!doctype html><p>panel</p>")
    }

    init() {
        super.init(title: "Panel", size: Size(width: 240, height: 120))
    }

    override func didAttach() {
        attachments += 1
    }

    override func didLoad() {
        loads += 1
        super.didLoad()
    }

    override func didClose() {
        closings += 1
    }
}

/// A status item with an icon for every platform and a window, and how it loads it, set by the test.
@MainActor
private final class PanelStatusItem: StatusItem {
    var panel: Window?
    var keepsLoaded = true
    var showsBeforeLoading = false

    override var icon: StatusItemIcon {
        everyPlatformIcon
    }

    override var window: Window? {
        panel
    }

    override var keepsWindowLoaded: Bool {
        keepsLoaded
    }

    override var showsWindowBeforeLoading: Bool {
        showsBeforeLoading
    }
}

/// A status item with a window set by the test, which counts its clicks and passes them on to the superclass or not.
@MainActor
private final class ClickingStatusItem: StatusItem {
    var panel: Window?
    var clicks = 0
    var callsSuper = true

    override var icon: StatusItemIcon {
        everyPlatformIcon
    }

    override var window: Window? {
        panel
    }

    override func didClick() {
        clicks += 1
        if callsSuper {
            super.didClick()
        }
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

        @Test func aClickShowsAndHidesTheWindowByDefault() {
            Desktop.shared.terminatesAfterLastWindowClosed = false
            let item = PanelStatusItem()
            let panel = CountingWindow()
            item.panel = panel
            Desktop.shared.attach(item)
            defer {
                Desktop.shared.detach(item)
            }
            item.didClick()
            #expect(panel.isVisible)
            item.didClick()
            #expect(!panel.isVisible)
        }

        @Test func aClickWithoutAWindowDoesNothingByDefault() {
            let item = PanelStatusItem()
            Desktop.shared.attach(item)
            defer {
                Desktop.shared.detach(item)
            }
            item.didClick()
            #expect(item.shownWindow == nil)
            #expect(item.isAttached)
        }

        @Test func anOverrideOfDidClickShowsTheWindowOnlyThroughTheSuperclass() {
            Desktop.shared.terminatesAfterLastWindowClosed = false
            let item = ClickingStatusItem()
            let panel = CountingWindow()
            item.panel = panel
            Desktop.shared.attach(item)
            defer {
                Desktop.shared.detach(item)
            }
            item.didClick()
            #expect(item.clicks == 1)
            #expect(panel.isVisible)

            item.callsSuper = false
            item.didClick()
            #expect(item.clicks == 2)
            #expect(panel.isVisible)

            item.callsSuper = true
            item.didClick()
            #expect(item.clicks == 3)
            #expect(!panel.isVisible)
        }

        @Test(.timeLimit(.minutes(1)))
        func aWindowThatIsntKeptLoadedIsAttachedOnlyWhileOpen() async throws {
            Desktop.shared.terminatesAfterLastWindowClosed = false
            let item = PanelStatusItem()
            let panel = CountingWindow()
            item.panel = panel
            item.keepsLoaded = false
            Desktop.shared.attach(item)
            defer {
                Desktop.shared.detach(item)
            }
            #expect(!panel.isAttached)
            #expect(panel.statusItem === item)

            // A click attaches it, hidden until its page has loaded.
            item.toggleWindow()
            #expect(panel.isAttached)
            #expect(!panel.isVisible)
            try await wait { panel.loads == 1 }
            #expect(panel.isVisible)

            // Hidden, it closes on the next turn, and stays the item's.
            panel.hide()
            #expect(panel.isAttached)
            try await wait { !panel.isAttached }
            #expect(panel.closings == 1)
            #expect(item.shownWindow === panel)
            #expect(panel.statusItem === item)

            // The next click attaches it again, and its page loads again; the one after closes it.
            item.toggleWindow()
            #expect(panel.attachments == 2)
            try await wait { panel.loads == 2 }
            #expect(panel.isVisible)
            item.toggleWindow()
            #expect(!panel.isVisible)
            try await wait { !panel.isAttached }
            #expect(panel.closings == 2)
        }

        @Test(.timeLimit(.minutes(1)))
        func aSecondClickBeforeThePageLoadsClosesTheWindowUnseen() async throws {
            Desktop.shared.terminatesAfterLastWindowClosed = false
            let item = PanelStatusItem()
            let panel = CountingWindow()
            item.panel = panel
            item.keepsLoaded = false
            Desktop.shared.attach(item)
            defer {
                Desktop.shared.detach(item)
            }
            item.toggleWindow()
            #expect(panel.isAttached)
            item.toggleWindow()
            #expect(!panel.isAttached)
            #expect(panel.closings == 1)
            try await Task.sleep(for: .milliseconds(300))
            #expect(panel.loads == 0)
            #expect(!panel.isVisible)

            // A third click opens it.
            item.toggleWindow()
            try await wait { panel.loads == 1 }
            #expect(panel.isVisible)
        }

        @Test(.timeLimit(.minutes(1)))
        func aWindowShownBeforeLoadingAppearsAtTheClick() async throws {
            Desktop.shared.terminatesAfterLastWindowClosed = false
            let item = PanelStatusItem()
            let panel = CountingWindow()
            item.panel = panel
            item.keepsLoaded = false
            item.showsBeforeLoading = true
            Desktop.shared.attach(item)
            defer {
                Desktop.shared.detach(item)
            }
            #expect(!panel.isAttached)
            item.toggleWindow()
            #expect(panel.isAttached)
            #expect(panel.isVisible)
            #expect(panel.loads == 0)

            // A second click hides it, which closes it.
            item.toggleWindow()
            #expect(!panel.isVisible)
            try await wait { !panel.isAttached }
            #expect(panel.closings == 1)
        }

        @Test(.timeLimit(.minutes(1)))
        func aWindowKeptLoadedIgnoresShowingBeforeLoadingAndStaysAttachedWhenHidden() async throws {
            Desktop.shared.terminatesAfterLastWindowClosed = false
            let item = PanelStatusItem()
            let panel = CountingWindow()
            item.panel = panel
            item.showsBeforeLoading = true
            Desktop.shared.attach(item)
            defer {
                Desktop.shared.detach(item)
            }
            #expect(panel.isAttached)
            try await wait { panel.loads == 1 }
            #expect(!panel.isVisible)

            item.toggleWindow()
            #expect(panel.isVisible)
            panel.hide()
            try await Task.sleep(for: .milliseconds(300))
            #expect(panel.isAttached)
            #expect(panel.closings == 0)
        }

        @Test(.timeLimit(.minutes(1)))
        func changingWhetherTheWindowIsKeptLoadedAttachesOrClosesIt() async throws {
            Desktop.shared.terminatesAfterLastWindowClosed = false
            let item = PanelStatusItem()
            let panel = CountingWindow()
            item.panel = panel
            item.keepsLoaded = false
            Desktop.shared.attach(item)
            defer {
                Desktop.shared.detach(item)
            }
            #expect(!panel.isAttached)

            item.keepsLoaded = true
            item.update()
            #expect(panel.isAttached)
            #expect(!panel.isVisible)

            item.keepsLoaded = false
            item.update()
            #expect(!panel.isAttached)
            #expect(panel.closings == 1)

            // Shown when it stops being kept loaded, it stays until it hides.
            item.keepsLoaded = true
            item.update()
            item.toggleWindow()
            #expect(panel.isVisible)
            item.keepsLoaded = false
            item.update()
            #expect(panel.isAttached)
            panel.hide()
            try await wait { !panel.isAttached }
            #expect(panel.closings == 2)
        }
    }
}
