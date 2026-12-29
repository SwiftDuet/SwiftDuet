@testable import SwiftDuet
import Testing

/// A hotkey that does nothing.
private func hotkey(_ id: String, _ shortcut: KeyboardShortcut, description: String = "") -> Hotkey {
    Hotkey(id, description: description, shortcut: shortcut) {
    }
}

/// Resolves hotkeys, recording their programming errors.
private func resolve(
    _ hotkeys: [Hotkey],
    identities: MenuItemIdentities = MenuItemIdentities(),
    menuShortcuts: Set<KeyboardShortcut> = [],
    errors: ProgrammingErrorRecorder = ProgrammingErrorRecorder()
) -> ResolvedHotkeys {
    ProgrammingErrors.$recorder.withValue(errors) {
        ResolvedHotkeys(hotkeys, identities: identities, owner: "TestWindow", menuShortcuts: menuShortcuts)
    }
}

/// Hotkeys in memory, which record the lists that reach the system.
@MainActor
private final class MemoryHotkeys: GlobalHotkeyBackend {
    /// The identifiers of each list registered, in order.
    var lists: [[String]] = []
    /// The hotkeys registered last.
    var hotkeys: [ResolvedHotkey] = []
    /// Receives presses, as the system's would.
    var press: (@MainActor @Sendable (MenuItemID) -> Void)?
    /// Receives failures, as the system's would.
    var fail: (@MainActor @Sendable (MenuItemID, HotkeyError) -> Void)?

    func start(
        press: @escaping @MainActor @Sendable (MenuItemID) -> Void,
        fail: @escaping @MainActor @Sendable (MenuItemID, HotkeyError) -> Void
    ) {
        self.press = press
        self.fail = fail
    }

    func register(_ hotkeys: [ResolvedHotkey]) {
        self.hotkeys = hotkeys
        lists.append(hotkeys.map(\.id))
    }
}

/// The rules of the hotkeys, the same on every platform.
@MainActor
struct HotkeyTests {
    @Test func hotkeysThatBreakARuleAreLeftOut() {
        let errors = ProgrammingErrorRecorder()
        let resolved = resolve([
            hotkey("first", "a"),
            hotkey("first", "b"),
            hotkey("", "c"),
            hotkey("same keys", "a"),
            hotkey("no modifier", KeyboardShortcut("d", modifiers: [])),
            hotkey("only shift", KeyboardShortcut("e", modifiers: .shift)),
            hotkey("not a key", " "),
            hotkey("F13", KeyboardShortcut(.function(13), modifiers: [])),
            hotkey("F5", KeyboardShortcut(.function(5), modifiers: [])),
        ], errors: errors)
        #expect(resolved.hotkeys.map(\.id) == ["first", "F5"])
        #expect(errors.messages.count == 7)
    }

    @Test func anUppercaseLetterIsTakenInLowercase() {
        let errors = ProgrammingErrorRecorder()
        let resolved = resolve([hotkey("a", "A")], errors: errors)
        #expect(resolved.hotkeys.map(\.shortcut) == ["a"])
        #expect(errors.messages.count == 1)
    }

    @Test func theMenuBarHasPriority() {
        let errors = ProgrammingErrorRecorder()
        let bar = ResolvedMenuBar(
            MenuBar {
                Menu("&File") {
                    MenuItem("&Save", shortcut: "s") {
                    }
                }
            },
            identities: MenuItemIdentities(),
            owner: "TestWindow"
        )
        let resolved = resolve(
            [hotkey("save", "s"), hotkey("refill", "r")],
            menuShortcuts: bar.shortcuts,
            errors: errors
        )
        #expect(resolved.hotkeys.map(\.id) == ["refill"])
        #expect(errors.messages.count == 1)
    }

    @Test func aHotkeyKeepsItsNumber() {
        let identities = MenuItemIdentities()
        let before = resolve([hotkey("a", "a"), hotkey("b", "b")], identities: identities)
        let after = resolve([hotkey("b", "x"), hotkey("c", "c")], identities: identities)
        #expect(before.hotkeys[1].number == after.hotkeys[0].number)
        #expect(after.hotkeys[1].number != before.hotkeys[0].number)
        #expect(after.hotkey(before.hotkeys[0].number) == nil)
    }

    @Test func nothingIsRegisteredBeforeTheApplicationStarts() {
        let backend = MemoryHotkeys()
        let hotkeys = GlobalHotkeys(backend: backend, windows: { [] }, fail: { _, _ in })
        hotkeys.set([hotkey("a", "a")])
        #expect(backend.lists.isEmpty)
        hotkeys.start()
        #expect(backend.lists == [["a"]])
        hotkeys.set([])
        #expect(backend.lists == [["a"], []])
    }

    @Test func onlyTheActionsChangeWithoutTheSystem() {
        let backend = MemoryHotkeys()
        let hotkeys = GlobalHotkeys(backend: backend, windows: { [] }, fail: { _, _ in })
        hotkeys.start()
        #expect(backend.lists.isEmpty)
        var pressed: [Int] = []
        for value in 1 ... 2 {
            hotkeys.set([Hotkey("a", description: "A", shortcut: "a") { pressed.append(value) }])
        }
        #expect(backend.lists == [["a"]])
        backend.press?(backend.hotkeys[0].number)
        #expect(pressed == [2])
        hotkeys.set([hotkey("a", "a", description: "Another")])
        #expect(backend.lists.count == 2)
    }

    @Test func failuresReachTheApplicationWhileTheHotkeyIsInTheList() {
        let backend = MemoryHotkeys()
        var failures: [String] = []
        let hotkeys = GlobalHotkeys(backend: backend, windows: { [] }, fail: { hotkey, error in
            failures.append("\(hotkey.id) \(error == .taken)")
        })
        hotkeys.set([hotkey("a", "a")])
        hotkeys.start()
        let number = backend.hotkeys[0].number
        backend.fail?(number, .taken)
        #expect(failures == ["a true"])
        hotkeys.set([])
        backend.fail?(number, .taken)
        backend.press?(number)
        #expect(failures.count == 1)
    }
}
