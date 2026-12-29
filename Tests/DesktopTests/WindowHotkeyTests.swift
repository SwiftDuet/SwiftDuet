@testable import SwiftDuet
import Testing

/// Hotkeys in memory, which the test presses.
@MainActor
private final class PressedHotkeys: GlobalHotkeyBackend {
    /// The hotkeys registered last.
    var hotkeys: [ResolvedHotkey] = []
    /// Receives the presses.
    var press: (@MainActor @Sendable (MenuItemID) -> Void)?

    func start(
        press: @escaping @MainActor @Sendable (MenuItemID) -> Void,
        fail: @escaping @MainActor @Sendable (MenuItemID, HotkeyError) -> Void
    ) {
        self.press = press
    }

    func register(_ hotkeys: [ResolvedHotkey]) {
        self.hotkeys = hotkeys
    }
}

/// A window whose hotkey, and menu item, can change.
private final class HotkeyWindow: Window {
    /// The shortcut of the window's hotkey.
    var shortcut: KeyboardShortcut = "j"
    /// The shortcut of the item of the window's menu bar, or `nil` for no menu bar.
    var menuShortcut: KeyboardShortcut?
    /// Whether the window updates its hotkeys while they're read, which is a programming error.
    var updatesWhileReading = false
    /// Called when the hotkey is pressed.
    let pressed: @MainActor () -> Void

    override var page: any Page {
        LiteralPage(html: "<!doctype html><p>hotkeys</p>")
    }

    override var hotkeys: [Hotkey] {
        if updatesWhileReading {
            updateHotkeys()
        }
        return [Hotkey("test", description: "Test", shortcut: shortcut) { self.pressed() }]
    }

    override var menuBar: MenuBar? {
        menuShortcut.map { shortcut in
            MenuBar {
                Menu("&File") {
                    MenuItem("&Item", shortcut: shortcut) {
                    }
                }
            }
        }
    }

    init(pressed: @escaping @MainActor () -> Void = {
    }) {
        self.pressed = pressed
        super.init(title: "Hotkeys")
    }

    override func didLoad() {
        // Stays hidden.
    }
}

extension ScreenTests {
    /// The hotkeys of attached windows, and how they share the application's global ones.
    @MainActor
    @Suite(.serialized)
    struct WindowHotkeyTests {
        init() {
            Desktop.shared.terminatesAfterLastWindowClosed = false
        }

        @Test func aWindowHasHotkeysWhileAttached() {
            let window = HotkeyWindow()
            #expect(window.resolvedHotkeys.hotkeys.isEmpty)
            Desktop.shared.attach(window)
            #expect(window.resolvedHotkeys.hotkeys.map(\.shortcut) == ["j"])
            window.shortcut = "k"
            #expect(window.resolvedHotkeys.hotkeys.map(\.shortcut) == ["j"])
            window.updateHotkeys()
            #expect(window.resolvedHotkeys.hotkeys.map(\.shortcut) == ["k"])
            window.close()
            #expect(window.resolvedHotkeys.hotkeys.isEmpty)
        }

        @Test func theMenuBarOfTheWindowHasPriority() {
            let window = HotkeyWindow()
            Desktop.shared.attach(window)
            defer { window.close() }
            let errors = ProgrammingErrorRecorder()
            ProgrammingErrors.$recorder.withValue(errors) {
                window.menuShortcut = "j"
                window.updateMenuBar()
            }
            #expect(errors.messages.count == 1)
            #expect(window.resolvedHotkeys.hotkeys.isEmpty)
            window.menuShortcut = nil
            window.updateMenuBar()
            #expect(window.resolvedHotkeys.hotkeys.count == 1)
        }

        @Test func updatingTheHotkeysWhileTheyAreReadIsAProgrammingError() {
            let window = HotkeyWindow()
            Desktop.shared.attach(window)
            defer { window.close() }
            let errors = ProgrammingErrorRecorder()
            ProgrammingErrors.$recorder.withValue(errors) {
                window.updatesWhileReading = true
                window.updateHotkeys()
            }
            #expect(errors.messages.count == 1)
        }

        @Test func theWindowThatHadTheFocusLastRespondsToAGlobalHotkey() throws {
            var responses: [String] = []
            let first = HotkeyWindow { responses.append("first") }
            let second = HotkeyWindow { responses.append("second") }
            let other = HotkeyWindow { responses.append("other") }
            other.shortcut = "k"
            for window in [first, second, other] {
                Desktop.shared.attach(window)
            }
            defer {
                for window in [first, second, other] {
                    window.close()
                }
            }
            let backend = PressedHotkeys()
            let hotkeys = GlobalHotkeys(backend: backend, windows: { [first, second, other] }, fail: { _, _ in })
            hotkeys.set([Hotkey("global", description: "Global", shortcut: "j") { responses.append("global") }])
            hotkeys.start()
            let number = try #require(backend.hotkeys.first?.number)

            second.focusGained()
            backend.press?(number)
            first.focusGained()
            backend.press?(number)
            // A window without the hotkey doesn't take it from those that have it.
            other.focusGained()
            backend.press?(number)
            #expect(responses == ["second", "first", "first"])

            first.close()
            second.close()
            backend.press?(number)
            #expect(responses.last == "global")
        }
    }
}
