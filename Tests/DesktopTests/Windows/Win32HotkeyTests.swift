@testable import SwiftDuet
import Testing
import WindowsLayer
import WinSDK

/// A window that counts the presses of its hotkey, F6.
private final class HotkeyWindow: Window {
    /// How many times the hotkey was pressed.
    private(set) var presses = 0

    override var page: any Page {
        LiteralPage(html: "")
    }

    override var hotkeys: [Hotkey] {
        [
            Hotkey("test", description: "Test", shortcut: KeyboardShortcut(.function(6), modifiers: [])) {
                self.presses += 1
            },
        ]
    }

    override func didLoad() {
        // Stays hidden.
    }
}

extension ScreenTests {
    /// The hotkeys of real, hidden Win32 windows, and those that the system registers.
    @MainActor
    @Suite(.serialized)
    struct Win32HotkeyTests {
        @Test func aKeyOfTheWindowPressesItsHotkey() async throws {
            Session.prepare()
            let window = HotkeyWindow()
            Desktop.shared.attach(window)
            defer { window.close() }
            let native = try #require(window.native)
            await native.settle()
            PostMessageW(native.handle, UINT(WM_KEYDOWN), WPARAM(VK_F6), 0)
            #expect(await wait { window.presses == 1 })
        }

        @Test func aShortcutThatIsTakenFails() async throws {
            Session.prepare()
            let modifiers: KeyboardShortcut.Modifiers = [.control, .option, .shift]
            // Another registration has the shortcut: this thread's, instead of another application's.
            let flags = UINT(MOD_CONTROL | MOD_ALT | MOD_SHIFT)
            try #require(RegisterHotKey(nil, 1, flags, UINT(VK_F9)))
            defer { UnregisterHotKey(nil, 1) }
            let backend = HotkeyRegistration()
            var failures: [MenuItemID: HotkeyError] = [:]
            backend.start(press: { _ in }, fail: { failures[$0] = $1 })
            let hotkeys = ResolvedHotkeys([
                Hotkey("free", description: "", shortcut: KeyboardShortcut(.function(8), modifiers: modifiers)) {
                },
                Hotkey("taken", description: "", shortcut: KeyboardShortcut(.function(9), modifiers: modifiers)) {
                },
                Hotkey("no key", description: "", shortcut: KeyboardShortcut("漢", modifiers: modifiers)) {
                },
            ], identities: MenuItemIdentities(), owner: "the application").hotkeys
            backend.register(hotkeys)
            defer { backend.register([]) }
            #expect(await wait { failures.count == 2 })
            #expect(failures[hotkeys[1].number] == .taken)
            #expect(failures[hotkeys[2].number] == .noKey)
        }
    }
}
