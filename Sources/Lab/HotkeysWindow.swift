import Foundation
import SwiftDuet

/// Demonstration window for ``Window/hotkeys`` and ``Desktop/globalHotkeys``.
///
/// The page chooses the application's global hotkey, and whether the window has a hotkey with the same shortcut, which
/// then has priority. A second window shows which one responds when both have it. The log says what responded, which
/// keys reached the page, and which global hotkeys the system refused.
@Exposed("Web/HotkeysWindow.js")
final class HotkeysWindow: LogWindow {
    /// The shortcuts that the page offers for the global hotkey, by their names. None is in the standard menu bar or is
    /// the window's own.
    private static let shortcuts: [String: KeyboardShortcut] = [
        "Command/Ctrl + Option/Alt + K": KeyboardShortcut("k", modifiers: [.command, .option]),
        "Command/Ctrl + Shift + Y": KeyboardShortcut("y", modifiers: [.command, .shift]),
        "Option/Alt + J": KeyboardShortcut("j", modifiers: .option),
        "F9": KeyboardShortcut(.function(9), modifiers: []),
        "Command/Ctrl + 漢, which no key types": KeyboardShortcut("漢"),
    ]

    /// The names of the shortcuts for the global hotkey.
    @Tell var choices: [String] = HotkeysWindow.shortcuts.keys.sorted()
    /// Whether this is the second window, which opens no other.
    @Tell var isSecond: Bool
    /// Whether the window has a hotkey with the shortcut of the global one.
    @Tell var answersGlobalHotkey = false
    /// The other window, created when it's first asked for.
    private lazy var second = HotkeysWindow(beside: self, isSecond: true)

    /// HTML page with the choices and the event log.
    override var page: any Page {
        LocalPage(lab: "hotkeys")
    }

    /// The window's own hotkey, and the one with the shortcut of the global hotkey, if the page asked for it.
    override var hotkeys: [Hotkey] {
        var hotkeys = [
            Hotkey("window", description: "Log a line", shortcut: "j") { self.log("Window.hotkeys: the window's own") },
        ]
        if answersGlobalHotkey, let global = Desktop.shared.globalHotkeys.first {
            hotkeys.append(Hotkey("shared", description: global.description, shortcut: global.shortcut) {
                self.log("Window.hotkeys: the global shortcut")
                self.activate()
            })
        }
        return hotkeys
    }

    /// Creates the window positioned beside `window`.
    ///
    /// - Parameters:
    ///   - window: The window to be beside.
    ///   - isSecond: Whether it's the second one, which opens no other.
    init(beside window: Window, isSecond: Bool = false) {
        self.isSecond = isSecond
        super.init(
            title: isSecond ? "SwiftDuet Lab: Hotkeys (second)" : "SwiftDuet Lab: Hotkeys",
            size: Size(width: 520, height: 620),
            position: .beside(window, isSecond ? .rightTop : .belowLeft, spacing: 16)
        )
    }

    /// Replaces the application's global hotkey with one that has the shortcut called `choice`.
    @Invocable func registerGlobalHotkey(choice: String) {
        guard let shortcut = Self.shortcuts[choice] else {
            return
        }
        log("Desktop.shared.globalHotkeys = [\(choice)]")
        setGlobalHotkeys([
            Hotkey("global", description: "Show the hotkeys window", shortcut: shortcut) { [weak self] in
                self?.log("Desktop.globalHotkeys")
                self?.open()
                self?.activate()
            },
        ])
    }

    /// Leaves the application without global hotkeys.
    @Invocable func removeGlobalHotkey() {
        log("Desktop.shared.globalHotkeys = []")
        setGlobalHotkeys([])
    }

    /// Changes whether the window has a hotkey with the shortcut of the global one.
    @Invocable func setAnswersGlobalHotkey(answers: Bool) {
        answersGlobalHotkey = answers
        updateHotkeys()
    }

    /// Hides the window, which the global hotkey, or its own with the same shortcut, shows again.
    @Invocable func hideWindow() {
        log("hide()")
        hide()
    }

    /// Opens the second window.
    @Invocable func openSecondWindow() {
        second.open()
    }

    /// Logs a key that reached the page, as those of the window's hotkeys mustn't.
    @Invocable func pageDidSee(key: String) {
        log("page: keydown \(key)")
    }

    /// Logs the failure that the delegate was told of.
    func didFailToRegister(_ hotkey: Hotkey, error: HotkeyError) {
        log("DesktopDelegate.didFailToRegister(\"\(hotkey.id)\"): \(error)")
    }

    /// Sets the global hotkeys, and has each window of this class read its own again, since they follow them.
    private func setGlobalHotkeys(_ hotkeys: [Hotkey]) {
        Desktop.shared.globalHotkeys = hotkeys
        for case let window as HotkeysWindow in Desktop.shared.windows {
            window.updateHotkeys()
        }
    }
}
