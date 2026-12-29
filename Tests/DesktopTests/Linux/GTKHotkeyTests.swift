@testable import SwiftDuet
import CGTK
import Testing

/// A window that counts the presses of its hotkey.
private final class HotkeyWindow: Window {
    /// How many times the hotkey was pressed.
    private(set) var presses = 0

    override var page: any Page {
        LiteralPage(html: "<!doctype html>")
    }

    override var hotkeys: [Hotkey] {
        [Hotkey("test", description: "Test", shortcut: "j") { self.presses += 1 }]
    }

    override func didLoad() {
        // Stays hidden.
    }
}

extension ScreenTests {
    /// Gives GTK windows hotkeys, and presses them as GTK's shortcuts would.
    @MainActor
    @Suite(.serialized)
    struct GTKHotkeyTests {
        @Test(.enabled(if: Session.hasScreen, "GTK needs a display"))
        func aPressReachesTheWindow() async throws {
            Session.prepare()
            let window = HotkeyWindow()
            Desktop.shared.attach(window)
            defer { window.close() }
            let gtkWindow = try #require(window.native).window
            let number = try #require(window.resolvedHotkeys.hotkeys.first?.number)
            GTKThread.post {
                let widget: UnsafeMutablePointer<GtkWidget> = gObject(gtkWindow.window)
                _ = gtk_widget_activate_action_variant(widget, "\(GTKWindow.hotkeyPrefix).hotkey\(number)", nil)
            }
            #expect(await wait { window.presses == 1 })
        }
    }
}
