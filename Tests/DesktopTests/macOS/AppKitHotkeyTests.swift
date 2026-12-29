@testable import SwiftDuet
import AppKit
import Carbon.HIToolbox
import Testing

/// A window that counts the presses of its hotkeys.
private final class CountingWindow: Window {
    /// The identifiers of the hotkeys pressed, in order.
    var presses: [String] = []

    override var page: any Page {
        LiteralPage(html: "<!doctype html><p>hotkeys</p>")
    }

    override var hotkeys: [Hotkey] {
        [
            Hotkey("command", description: "", shortcut: "j") { self.presses.append("command") },
            Hotkey("option", description: "", shortcut: KeyboardShortcut("j", modifiers: .option)) {
                self.presses.append("option")
            },
            Hotkey("F5", description: "", shortcut: KeyboardShortcut(.function(5), modifiers: [])) {
                self.presses.append("F5")
            },
        ]
    }
}

/// The hotkeys as AppKit and Carbon take them.
@MainActor
@Suite(.serialized)
struct AppKitHotkeyTests {
    init() {
        _ = Desktop.shared
        Desktop.shared.terminatesAfterLastWindowClosed = false
    }

    /// A key-down event in `window`, as AppKit gives it.
    private func keyDown(
        _ characters: String,
        code: Int,
        modifiers: NSEvent.ModifierFlags,
        in window: NSWindow
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: UInt16(code)
        ))
    }

    @Test func theKeysOfTheWindowPressItsHotkeysBeforeThePage() throws {
        let window = CountingWindow()
        Desktop.shared.attach(window)
        defer { window.close() }
        let native = try #require(window.native)
        #expect(native.window.makeFirstResponder(native.webView.webView))
        let F5 = String(UnicodeScalar(UInt16(NSF5FunctionKey))!)
        // The key equivalents, which AppKit offers to the window's views first.
        #expect(try native.window.performKeyEquivalent(
            with: keyDown("j", code: kVK_ANSI_J, modifiers: .command, in: native.window)
        ))
        // The other keys, which go to the page.
        try native.window.sendEvent(keyDown("j", code: kVK_ANSI_J, modifiers: .option, in: native.window))
        try native.window.sendEvent(keyDown(F5, code: kVK_F5, modifiers: .function, in: native.window))
        try native.window.sendEvent(keyDown("j", code: kVK_ANSI_J, modifiers: [], in: native.window))
        #expect(window.presses == ["command", "option", "F5"])
    }

    @Test func shortcutsHaveTheirKeysAndModifiers() throws {
        let layout = KeyboardLayout()
        let up = try #require(KeyboardShortcut(.upArrow, modifiers: [.control, .option]).carbonKey(in: layout))
        #expect(up.code == UInt32(kVK_UpArrow))
        #expect(up.modifiers == UInt32(controlKey | optionKey))
        let F12 = try #require(KeyboardShortcut(.function(12), modifiers: []).carbonKey(in: layout))
        #expect(F12.code == UInt32(kVK_F12))
        #expect(F12.modifiers == 0)
        let letter = try #require(KeyboardShortcut("j", modifiers: [.command, .shift]).carbonKey(in: layout))
        #expect(letter.modifiers == UInt32(cmdKey | shiftKey))
        #expect(layout.key(typing: "j")?.needsShift == false)
        #expect(KeyboardShortcut("漢").carbonKey(in: layout) == nil)
    }

    @Test func carbonsEventsPressTheRegisteredHotkeys() async throws {
        let backend = CarbonHotkeys()
        var presses: [UInt16] = []
        var failures: [(UInt16, HotkeyError)] = []
        backend.start(press: { presses.append($0) }, fail: { failures.append(($0, $1)) })
        let modifiers: KeyboardShortcut.Modifiers = [.command, .control, .option, .shift]
        let hotkeys = ResolvedHotkeys([
            Hotkey("F12", description: "", shortcut: KeyboardShortcut(.function(12), modifiers: modifiers)) {
            },
            Hotkey("no key", description: "", shortcut: KeyboardShortcut("漢", modifiers: modifiers)) {
            },
        ], identities: MenuItemIdentities(), owner: "the application").hotkeys
        backend.register(hotkeys)
        defer { backend.register([]) }
        #expect(backend.registrations.count == 1)
        // Failures come after the call.
        #expect(failures.isEmpty)
        for _ in 0 ..< 100 where failures.isEmpty {
            await Task.yield()
        }
        #expect(failures.map(\.0) == [hotkeys[1].number])
        #expect(failures.first?.1 == .noKey)

        var event: EventRef?
        CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event)
        var id = EventHotKeyID(signature: 0x5344_686B, id: UInt32(hotkeys[0].number))
        SetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            MemoryLayout<EventHotKeyID>.size,
            &id
        )
        #expect(SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr)
        #expect(presses == [hotkeys[0].number])
    }
}
