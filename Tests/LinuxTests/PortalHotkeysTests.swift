@testable import SwiftDuet
import CGTK
import Testing

/// What the desktop's portal is given for the global hotkeys, and what it gives back.
struct PortalHotkeysTests {
    /// Parses a value in GVariant's text format, which the caller must unref.
    private func value(_ text: String) throws -> OpaquePointer {
        try #require(g_variant_parse(nil, text, nil, nil, nil))
    }

    @Test func triggersFollowTheSpecification() {
        /// The trigger of a shortcut.
        func trigger(_ shortcut: KeyboardShortcut) -> String? {
            PortalShortcut(id: "a", description: "A", shortcut: shortcut).trigger
        }
        #expect(trigger("v") == "CTRL+v")
        #expect(trigger(KeyboardShortcut("v", modifiers: [.command, .shift])) == "CTRL+SHIFT+v")
        #expect(trigger(KeyboardShortcut(.return, modifiers: [.control, .option])) == "CTRL+ALT+Return")
        #expect(trigger(KeyboardShortcut(.function(5), modifiers: [])) == "F5")
        #expect(trigger(",") == "CTRL+comma")
    }

    @Test func shortcutsHaveTheirDescriptionAndTrigger() {
        let value = g_variant_ref_sink(PortalShortcut.value(of: [
            PortalShortcut(id: "show", description: "Show it", shortcut: "v"),
        ]))!
        defer { g_variant_unref(value) }
        let text = g_variant_print(value, 0)!
        defer { g_free(text) }
        #expect(String(cString: g_variant_get_type_string(value)) == "a(sa{sv})")
        #expect(String(cString: text)
            == "[('show', {'description': <'Show it'>, 'preferred_trigger': <'CTRL+v'>})]")
    }

    @Test func answersSayWhatTheDesktopTook() throws {
        let created = try value("(uint32 0, {'session_handle': <'/session/a'>})")
        defer { g_variant_unref(created) }
        #expect(PortalAnswer(created) == .success(.init(session: "/session/a")))

        let bound = try value("""
        (uint32 0, {'shortcuts': <[('a', {'description': <'A'>}), ('b', {'trigger_description': <'Ctrl+B'>})]>})
        """)
        defer { g_variant_unref(bound) }
        #expect(PortalAnswer(bound) == .success(.init(shortcuts: ["a", "b"])))

        let cancelled = try value("(uint32 1, @a{sv} {})")
        defer { g_variant_unref(cancelled) }
        #expect(PortalAnswer(cancelled) == .cancelled)

        for text in ["(uint32 2, @a{sv} {})", "('no', 1)"] {
            let other = try value(text)
            defer { g_variant_unref(other) }
            guard case .failed = PortalAnswer(other) else {
                Issue.record("\(text) should have failed")
                continue
            }
        }
    }

    @Test func pressesHaveTheirSessionAndToken() throws {
        let press = try value("""
        (objectpath '/session/a', 'show', uint64 5, {'activation_token': <'token'>})
        """)
        defer { g_variant_unref(press) }
        let read = try #require(PortalPress(press))
        #expect(read.session == "/session/a")
        #expect(read.id == "show")
        #expect(read.activationToken == "token")

        let other = try value("('show', 1)")
        defer { g_variant_unref(other) }
        #expect(PortalPress(other) == nil)
    }

    @Test func pathsHaveTheConnectionsName() {
        #expect(PortalConnection.sender(named: ":1.42") == "1_42")
    }

    @Test func aRequestKeepsItsFirstAnswer() async {
        let request = PortalRequest(path: "/request/a")
        request.finish(with: .cancelled)
        request.finish(with: .abandoned)
        #expect(await request.answer() == .cancelled)

        let later = PortalRequest(path: "/request/b")
        async let answer = later.answer()
        later.finish(with: .success(.init()))
        #expect(await answer == .success(.init()))
    }
}
