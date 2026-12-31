import ArgumentParser
import Foundation
import SwiftDuetCLI
import SwiftDuetGenerator
import Testing

/// Tests for `sd-cli`'s clang-inspired terminal formatting, colour resolution, source diagnostics, and CLI options.
@Suite("ConsoleStyle")
struct ConsoleStyleTests {
    // MARK: - Colour Resolution

    @Test func `Explicit --color always and never override environment and TTY`() {
        #expect(ConsoleStyle.resolveColorSupport(
            mode: .never,
            environment: ["CLICOLOR_FORCE": "1"],
            isTerminal: true,
            supportsTrueColor: true
        ) == .none)

        #expect(ConsoleStyle.resolveColorSupport(
            mode: .always,
            environment: ["NO_COLOR": "1", "TERM": "dumb"],
            isTerminal: false,
            supportsTrueColor: true
        ) == .trueColor)

        #expect(ConsoleStyle.resolveColorSupport(
            mode: .always,
            environment: [:],
            isTerminal: false,
            supportsTrueColor: false
        ) == .ansi256)
    }

    @Test func `Auto mode honours NO_COLOR, CLICOLOR_FORCE, CLICOLOR, TERM and TTY`() {
        // Non-TTY defaults to plain text.
        #expect(ConsoleStyle.resolveColorSupport(
            mode: .auto,
            environment: [:],
            isTerminal: false,
            supportsTrueColor: true
        ) == .none)

        // TTY enables true colour or 256-colour.
        #expect(ConsoleStyle.resolveColorSupport(
            mode: .auto,
            environment: [:],
            isTerminal: true,
            supportsTrueColor: true
        ) == .trueColor)

        #expect(ConsoleStyle.resolveColorSupport(
            mode: .auto,
            environment: [:],
            isTerminal: true,
            supportsTrueColor: false
        ) == .ansi256)

        // NO_COLOR disables colour even on a TTY or with CLICOLOR_FORCE.
        #expect(ConsoleStyle.resolveColorSupport(
            mode: .auto,
            environment: ["NO_COLOR": "1", "CLICOLOR_FORCE": "1"],
            isTerminal: true,
            supportsTrueColor: true
        ) == .none)

        // Empty NO_COLOR has no effect per the NO_COLOR specification.
        #expect(ConsoleStyle.resolveColorSupport(
            mode: .auto,
            environment: ["NO_COLOR": ""],
            isTerminal: true,
            supportsTrueColor: true
        ) == .trueColor)

        // CLICOLOR_FORCE enables colour when piped.
        #expect(ConsoleStyle.resolveColorSupport(
            mode: .auto,
            environment: ["CLICOLOR_FORCE": "1"],
            isTerminal: false,
            supportsTrueColor: true
        ) == .trueColor)

        // CLICOLOR_FORCE=0 does not force colour.
        #expect(ConsoleStyle.resolveColorSupport(
            mode: .auto,
            environment: ["CLICOLOR_FORCE": "0"],
            isTerminal: false,
            supportsTrueColor: true
        ) == .none)

        // CLICOLOR=0 and TERM=dumb disable colour on a TTY.
        #expect(ConsoleStyle.resolveColorSupport(
            mode: .auto,
            environment: ["CLICOLOR": "0"],
            isTerminal: true,
            supportsTrueColor: true
        ) == .none)

        #expect(ConsoleStyle.resolveColorSupport(
            mode: .auto,
            environment: ["TERM": "dumb"],
            isTerminal: true,
            supportsTrueColor: true
        ) == .none)
    }

    // MARK: - Message Formatting

    @Test func `Plain messages prefix every line with sd-cli and severity`() {
        #expect(ConsoleStyle.format("Wrote Web/Main.ts", support: .none) == "sd-cli: Wrote Web/Main.ts")
        #expect(ConsoleStyle
            .format("key ignored", severity: .warning, support: .none) == "sd-cli: warning: key ignored")
        #expect(ConsoleStyle.format("file missing", severity: .error, support: .none) == "sd-cli: error: file missing")
        #expect(ConsoleStyle.format("quote the key", severity: .note, support: .none) == "sd-cli: note: quote the key")
        #expect(
            ConsoleStyle.format("Up to date", timestamp: "[14:03:12]", support: .none)
                == "sd-cli: [14:03:12] Up to date"
        )
    }

    @Test func `Multi-line messages repeat sd-cli on every line without trailing whitespace on blank lines`() {
        let message = "the profile needs tools:\n- codesign\n\n- xcrun"
        let formatted = ConsoleStyle.format(message, severity: .error, support: .none)
        let lines = formatted.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines == [
            "sd-cli: error: the profile needs tools:",
            "sd-cli: - codesign",
            "sd-cli:",
            "sd-cli: - xcrun",
        ])
        #expect(lines.allSatisfy { $0.hasPrefix("sd-cli:") })
    }

    @Test func `True colour uses bold default prefix, teal message, no background, and clang severities`() {
        let info = ConsoleStyle.format("Wrote Main.ts", support: .trueColor)
        #expect(info == "\u{1B}[1msd-cli:\u{1B}[0m \u{1B}[38;2;92;202;191mWrote Main.ts\u{1B}[0m")
        #expect(!info.contains("48;"))

        let warning = ConsoleStyle.format("unknown key", severity: .warning, support: .trueColor)
        #expect(
            warning
                == "\u{1B}[1msd-cli:\u{1B}[0m \u{1B}[1;35mwarning:\u{1B}[0m \u{1B}[38;2;92;202;191munknown key\u{1B}[0m"
        )

        let error = ConsoleStyle.format("build failed", severity: .error, support: .trueColor)
        #expect(
            error
                == "\u{1B}[1msd-cli:\u{1B}[0m \u{1B}[1;31merror:\u{1B}[0m \u{1B}[38;2;92;202;191mbuild failed\u{1B}[0m"
        )

        let note = ConsoleStyle.format("try quoting", severity: .note, support: .trueColor)
        #expect(
            note
                == "\u{1B}[1msd-cli:\u{1B}[0m \u{1B}[1;36mnote:\u{1B}[0m \u{1B}[38;2;92;202;191mtry quoting\u{1B}[0m"
        )
    }

    @Test func `256-colour mode uses palette index 79 without background`() {
        let line = ConsoleStyle.format("Made App.app", support: .ansi256)
        #expect(line == "\u{1B}[1msd-cli:\u{1B}[0m \u{1B}[38;5;79mMade App.app\u{1B}[0m")
        #expect(!line.contains("48;"))
    }

    @Test func `Watch timestamps are dimmed in colour mode`() {
        let line = ConsoleStyle.format("Up to date", timestamp: "[14:03:12]", support: .trueColor)
        #expect(
            line
                == "\u{1B}[1msd-cli:\u{1B}[0m \u{1B}[2m[14:03:12]\u{1B}[0m \u{1B}[38;2;92;202;191mUp to date\u{1B}[0m"
        )
    }

    // MARK: - Clang-Style Diagnostics

    @Test func `Diagnostic with source line renders clang gutter and aligned caret`() {
        let formatted = ConsoleStyle.formatDiagnostic(
            path: "Sources/MainWindow.swift",
            line: 12,
            column: 11,
            message: "can't infer the type of 'count'",
            sourceLine: "    @Tell var count = make()",
            support: .none
        )
        #expect(formatted == """
        sd-cli: Sources/MainWindow.swift:12:11: error: can't infer the type of 'count'
        sd-cli:   12 |     @Tell var count = make()
        sd-cli:      |           ^
        """)
    }

    @Test func `Diagnostic expands tabs and handles multi-byte UTF-8 before the column`() {
        // "\t// café " has bytes: \t (1) + "// caf" (6) + "é" (2) + " " (1) = 10 bytes -> column 11 is 'x'.
        // Visual columns: \t -> 4 spaces + "// café " (8 chars) = 12 visual columns before 'x'.
        let formatted = ConsoleStyle.formatDiagnostic(
            path: "Main.swift",
            line: 3,
            column: 11,
            message: "bad token",
            sourceLine: "\t// café x",
            support: .none
        )
        #expect(formatted == """
        sd-cli: Main.swift:3:11: error: bad token
        sd-cli:    3 |     // café x
        sd-cli:      |             ^
        """)
    }

    @Test func `Diagnostic without line renders single line`() {
        let formatted = ConsoleStyle.formatDiagnostic(
            path: "Missing.swift",
            line: nil,
            column: nil,
            message: "no such file or directory",
            support: .none
        )
        #expect(formatted == "sd-cli: Missing.swift: error: no such file or directory")
    }

    @Test func `Coloured diagnostic highlights location, error, gutter, source, and green caret`() {
        let formatted = ConsoleStyle.formatDiagnostic(
            path: "App.swift",
            line: 4,
            column: 5,
            message: "missing type",
            sourceLine: "    var x = 1",
            support: .trueColor
        )
        let lines = formatted.split(separator: "\n").map(String.init)
        #expect(lines.count == 3)
        #expect(lines[0] == "\u{1B}[1msd-cli:\u{1B}[0m \u{1B}[1mApp.swift:4:5:\u{1B}[0m "
            + "\u{1B}[1;31merror:\u{1B}[0m \u{1B}[38;2;92;202;191mmissing type\u{1B}[0m")
        #expect(lines[1] == "\u{1B}[1msd-cli:\u{1B}[0m \u{1B}[2m   4 |\u{1B}[0m "
            + "\u{1B}[38;2;92;202;191m    var x = 1\u{1B}[0m")
        #expect(lines[2] == "\u{1B}[1msd-cli:\u{1B}[0m \u{1B}[2m     |\u{1B}[0m     \u{1B}[1;32m^\u{1B}[0m")
    }

    @Test func `sourceLine reads 1-based lines and strips CRLF`() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("sd-cli-test-\(UUID().uuidString).swift")
        try "first\r\nsecond\nthird".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }

        #expect(ConsoleStyle.sourceLine(at: file.path, line: 1) == "first")
        #expect(ConsoleStyle.sourceLine(at: file.path, line: 2) == "second")
        #expect(ConsoleStyle.sourceLine(at: file.path, line: 3) == "third")
        #expect(ConsoleStyle.sourceLine(at: file.path, line: 0) == nil)
        #expect(ConsoleStyle.sourceLine(at: file.path, line: 4) == nil)
    }

    // MARK: - JSON & CLI Option Parsing

    @Test func `encodeJSON produces sorted keys and unescaped slashes`() throws {
        struct Sample: Encodable {
            let path: String
            let ok: Bool
        }
        let compact = String(
            decoding: ConsoleStyle.encodeJSON(Sample(path: "a/b.ts", ok: true), compact: true),
            as: UTF8.self
        )
        #expect(compact == #"{"ok":true,"path":"a/b.ts"}"#)
        #expect(!compact.contains("\n"))

        let pretty = String(
            decoding: ConsoleStyle.encodeJSON(Sample(path: "a/b.ts", ok: true), compact: false),
            as: UTF8.self
        )
        #expect(pretty.contains("\n"))
        #expect(pretty.contains(#""path" : "a/b.ts""#))
    }

    @Test func `All subcommands accept --color, --quiet, and --json`() throws {
        _ = try SwiftDuetCLI.parseAsRoot(["generate", "Sources", "--color", "always", "-q", "--json"])
        _ = try SwiftDuetCLI.parseAsRoot(["cassette", "pack", "Web", "--color", "never", "--quiet", "--json"])
        _ = try SwiftDuetCLI.parseAsRoot(["cassette", "list", "Web.cassette", "--color", "auto", "-q", "--json"])
        _ = try SwiftDuetCLI.parseAsRoot(["cassette", "unpack", "Web.cassette", "--color", "never", "--json"])
        _ = try SwiftDuetCLI.parseAsRoot(["bundle", "-o", "Dist", "--color", "always", "-q", "--json"])
        _ = try SwiftDuetCLI.parseAsRoot(["bundle", "mailbox", "--color", "never", "-q", "--json"])
    }
}
