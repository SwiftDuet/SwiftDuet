import ArgumentParser
import Foundation
import SwiftDuetGenerator
#if os(Windows)
    import WinSDK
#endif

// MARK: - ColorMode

/// When `sd-cli` emits ANSI colour escape sequences.
package enum ColorMode: String, CaseIterable, ExpressibleByArgument, Sendable {
    /// Emit colours only when writing to a terminal (honouring `NO_COLOR`, `CLICOLOR_FORCE`, `CLICOLOR` and `TERM`).
    case auto
    /// Always emit ANSI colours, even when redirected or piped.
    case always
    /// Never emit ANSI colours.
    case never
}

// MARK: - OutputOptions

/// Shared output options available across `sd-cli` subcommands (`--color`, `--quiet`, `--json`).
package struct OutputOptions: ParsableArguments, Sendable {
    /// When to colour human-readable messages.
    @Option(
        name: .long,
        help: "When to colour messages: auto, always, or never."
    )
    package var color: ColorMode = .auto

    /// Whether to suppress progress messages while keeping warnings and errors.
    @Flag(
        name: [.short, .long],
        help: "Suppress progress messages."
    )
    package var quiet = false

    /// Whether to emit machine-readable JSON on standard output.
    @Flag(
        name: .long,
        help: "Emit machine-readable JSON on standard output."
    )
    package var json = false

    /// Creates default output options.
    package init() {
    }

    /// Creates a ``ConsoleStyle`` configured from these options.
    package var console: ConsoleStyle {
        ConsoleStyle(colorMode: color, isQuiet: quiet)
    }
}

// MARK: - ConsoleStyle

/// Formats and prints `sd-cli`'s own messages with a clang-inspired look and script-friendly structure.
///
/// Every human-readable line starts with `sd-cli:` in bold default foreground (white on dark terminals, dark on light
/// terminals), followed by optional clang-coloured severity labels (`error:` in bold red, `warning:` in bold magenta,
/// `note:` in bold cyan) and the message text in SwiftDuet's teal (`#5CCABF`, or 256-colour `#5FD7AF` when the terminal
/// doesn't report 24-bit colour). Multi-line messages repeat `sd-cli:` on every line so scripts can filter `sd-cli`'s
/// output from external build tools with `grep '^sd-cli:'`.
///
/// Colours are used only when the target stream is a terminal (unless overridden by `--color` or `CLICOLOR_FORCE`),
/// and disabled when `NO_COLOR` is set, `CLICOLOR=0`, or `TERM=dumb`.
package struct ConsoleStyle: Sendable {
    /// A stream that `sd-cli` writes to.
    package enum Stream: Sendable {
        /// Standard output.
        case output
        /// Standard error.
        case error
    }

    /// Severity of a formatted message.
    package enum Severity: Sendable {
        /// Routine progress or status message (no severity keyword).
        case info
        /// Supplementary note (`note:` in bold cyan).
        case note
        /// Non-fatal warning (`warning:` in bold magenta, matching clang).
        case warning
        /// Fatal or command error (`error:` in bold red, matching clang).
        case error
    }

    /// Colour capability resolved for a stream.
    package enum ColorSupport: Equatable, Sendable {
        /// Plain text without ANSI escapes.
        case none
        /// 256-colour ANSI palette (`#5FD7AF` teal).
        case ansi256
        /// 24-bit true colour (`#5CCABF` teal).
        case trueColor
    }

    /// The configured colour mode (`auto`, `always`, or `never`).
    package let colorMode: ColorMode
    /// Whether routine progress messages are suppressed.
    package let isQuiet: Bool

    /// Creates a console style.
    package init(colorMode: ColorMode = .auto, isQuiet: Bool = false) {
        self.colorMode = colorMode
        self.isQuiet = isQuiet
    }

    // MARK: - Printing

    /// Prints a routine progress message to standard output unless ``isQuiet`` is set.
    package func progress(_ text: String, timestamp: String? = nil) {
        guard !isQuiet else {
            return
        }
        write(Self.format(text, severity: .info, timestamp: timestamp, support: support(for: .output)), to: .output)
    }

    /// Prints a note message to `stream`.
    package func note(_ text: String, to stream: Stream = .error, timestamp: String? = nil) {
        write(Self.format(text, severity: .note, timestamp: timestamp, support: support(for: stream)), to: stream)
    }

    /// Prints a warning message to standard error.
    package func warning(_ text: String, timestamp: String? = nil) {
        write(Self.format(text, severity: .warning, timestamp: timestamp, support: support(for: .error)), to: .error)
    }

    /// Prints an error message to standard error.
    package func error(_ text: String, timestamp: String? = nil) {
        write(Self.format(text, severity: .error, timestamp: timestamp, support: support(for: .error)), to: .error)
    }

    /// Prints a clang-style source diagnostic (with source line and caret when available) to standard error.
    package func diagnostic(_ diagnostic: GeneratorDiagnostic, timestamp: String? = nil) {
        let sourceLine = diagnostic.line.flatMap { Self.sourceLine(at: diagnostic.path, line: $0) }
        let formatted = Self.formatDiagnostic(
            path: diagnostic.path,
            line: diagnostic.line,
            column: diagnostic.column,
            message: diagnostic.message,
            sourceLine: sourceLine,
            timestamp: timestamp,
            support: support(for: .error)
        )
        write(formatted, to: .error)
    }

    /// Encodes `value` as JSON and writes it to standard output followed by a newline.
    ///
    /// - Parameters:
    ///   - value: The value to encode.
    ///   - compact: When `true`, writes a single compact JSON line (for NDJSON streaming such as `--watch --json`).
    package func writeJSON(_ value: some Encodable, compact: Bool = false) {
        var data = Self.encodeJSON(value, compact: compact)
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }

    /// Encodes `value` as deterministic UTF-8 JSON (sorted keys, unescaped slashes).
    package static func encodeJSON(_ value: some Encodable, compact: Bool = false) -> Data {
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if !compact {
            formatting.insert(.prettyPrinted)
        }
        encoder.outputFormatting = formatting
        // Every CLI payload is made of Foundation/primitive Encodable values, so encoding cannot fail.
        return (try? encoder.encode(value)) ?? Data("{}".utf8)
    }

    // MARK: - Formatting

    /// Formats `text` with `sd-cli:` on every line, optional `timestamp`, severity label, and ANSI colours for
    /// `support`.
    package static func format(
        _ text: String,
        severity: Severity = .info,
        timestamp: String? = nil,
        support: ColorSupport
    ) -> String {
        let prefix = styledPrefix(support: support)
        let lines = splitLines(text)
        return lines.enumerated().map { index, line in
            if index == 0 {
                var parts = [prefix]
                if let timestamp, !timestamp.isEmpty {
                    parts.append(styledTimestamp(timestamp, support: support))
                }
                if let label = styledSeverity(severity, support: support) {
                    parts.append(label)
                }
                if !line.isEmpty {
                    parts.append(styledMessage(line, support: support))
                }
                return parts.joined(separator: " ")
            }
            if line.isEmpty {
                return prefix
            }
            return "\(prefix) \(styledMessage(line, support: support))"
        }
        .joined(separator: "\n")
    }

    /// Formats a clang-style diagnostic with `sd-cli:` on every line, optional source line, and caret indicator.
    package static func formatDiagnostic(
        path: String,
        line: Int?,
        column: Int?,
        message: String,
        sourceLine: String? = nil,
        timestamp: String? = nil,
        support: ColorSupport
    ) -> String {
        let prefix = styledPrefix(support: support)
        var location = path
        if let line {
            location += ":\(line)"
            if let column {
                location += ":\(column)"
            }
        }
        var headerParts = [prefix]
        if let timestamp, !timestamp.isEmpty {
            headerParts.append(styledTimestamp(timestamp, support: support))
        }
        headerParts.append(styledLocation("\(location):", support: support))
        if let label = styledSeverity(.error, support: support) {
            headerParts.append(label)
        }
        let messageLines = splitLines(message)
        if let first = messageLines.first, !first.isEmpty {
            headerParts.append(styledMessage(first, support: support))
        }
        var outputLines = [headerParts.joined(separator: " ")]
        for extra in messageLines.dropFirst() {
            if extra.isEmpty {
                outputLines.append(prefix)
            }
            else {
                outputLines.append("\(prefix) \(styledMessage(extra, support: support))")
            }
        }

        if let line, let sourceLine {
            let (expanded, caretOffset) = expandTabs(in: sourceLine, utf8Column: column)
            let numberText = String(line)
            let gutterWidth = max(4, numberText.count)
            let paddedNumber = String(repeating: " ", count: gutterWidth - numberText.count) + numberText
            let gutter = styledGutter("\(paddedNumber) |", support: support)
            if expanded.isEmpty {
                outputLines.append("\(prefix) \(gutter)")
            }
            else {
                outputLines.append("\(prefix) \(gutter) \(styledMessage(expanded, support: support))")
            }
            if let caretOffset {
                let blankGutter = styledGutter(String(repeating: " ", count: gutterWidth) + " |", support: support)
                let indent = String(repeating: " ", count: caretOffset)
                outputLines.append("\(prefix) \(blankGutter) \(indent)\(styledCaret(support: support))")
            }
        }
        return outputLines.joined(separator: "\n")
    }

    /// Reads the 1-based `line` from the UTF-8 file at `path`, stripping a trailing `\r`, or returns `nil` if the file
    /// cannot be read or has fewer lines.
    package static func sourceLine(at path: String, line: Int) -> String? {
        guard line >= 1, let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            return nil
        }
        let utf8 = text.utf8
        var current = 1
        var lineStart = utf8.startIndex
        while lineStart <= utf8.endIndex {
            let lineEnd = utf8[lineStart...].firstIndex(of: 0x0A) ?? utf8.endIndex
            if current == line {
                var contentEnd = lineEnd
                if contentEnd > lineStart {
                    let previous = utf8.index(before: contentEnd)
                    if utf8[previous] == 0x0D {
                        contentEnd = previous
                    }
                }
                return String(decoding: utf8[lineStart ..< contentEnd], as: UTF8.self)
            }
            guard lineEnd < utf8.endIndex else {
                break
            }
            current += 1
            lineStart = utf8.index(after: lineEnd)
            if lineStart == utf8.endIndex {
                break
            }
        }
        return nil
    }

    // MARK: - Colour Resolution

    /// Resolves colour capability from `--color`, environment variables, and terminal capabilities.
    package static func resolveColorSupport(
        mode: ColorMode,
        environment: [String: String],
        isTerminal: Bool,
        supportsTrueColor: Bool
    ) -> ColorSupport {
        let palette: ColorSupport = supportsTrueColor ? .trueColor : .ansi256
        switch mode {
        case .never:
            return .none
        case .always:
            return palette
        case .auto:
            if let noColor = environment["NO_COLOR"], !noColor.isEmpty {
                return .none
            }
            if let force = environment["CLICOLOR_FORCE"], !force.isEmpty, force != "0" {
                return palette
            }
            if environment["CLICOLOR"] == "0" {
                return .none
            }
            guard isTerminal, environment["TERM"] != "dumb" else {
                return .none
            }
            return palette
        }
    }

    /// Resolves colour capability for `stream` in the current process environment.
    package static func terminalSupport(for stream: Stream, mode: ColorMode) -> ColorSupport {
        let environment = ProcessInfo.processInfo.environment
        #if os(Windows)
            // Enable virtual terminal processing on the console when attached, even under --color always.
            let handle = GetStdHandle(stream == .output ? STD_OUTPUT_HANDLE : STD_ERROR_HANDLE)
            var consoleMode: DWORD = 0
            let isTerminal = GetConsoleMode(handle, &consoleMode)
                && SetConsoleMode(handle, consoleMode | DWORD(ENABLE_VIRTUAL_TERMINAL_PROCESSING))
            let supportsTrueColor = true
        #else
            let isTerminal = isatty(stream == .output ? STDOUT_FILENO : STDERR_FILENO) == 1
            let supportsTrueColor = ["truecolor", "24bit"].contains(environment["COLORTERM"]?.lowercased())
        #endif
        return resolveColorSupport(
            mode: mode,
            environment: environment,
            isTerminal: isTerminal,
            supportsTrueColor: supportsTrueColor
        )
    }

    // MARK: - Private Helpers

    /// ANSI reset escape sequence.
    private static let reset = "\u{1B}[0m"
    /// ANSI bold default-foreground escape sequence (white on dark terminals, dark on light terminals).
    private static let bold = "\u{1B}[1m"
    /// ANSI dim escape sequence for secondary metadata such as timestamps and line-number gutters.
    private static let dim = "\u{1B}[2m"
    /// ANSI bold red for `error:` (matching clang).
    private static let boldRed = "\u{1B}[1;31m"
    /// ANSI bold magenta for `warning:` (matching clang; readable on dark and light backgrounds).
    private static let boldMagenta = "\u{1B}[1;35m"
    /// ANSI bold cyan for `note:`.
    private static let boldCyan = "\u{1B}[1;36m"
    /// ANSI bold green for source diagnostic carets `^` (matching clang).
    private static let boldGreen = "\u{1B}[1;32m"
    /// 24-bit true colour for SwiftDuet's teal (`#5CCABF`).
    private static let tealTrueColor = "\u{1B}[38;2;92;202;191m"
    /// 256-colour fallback for SwiftDuet's teal (index 79, `#5FD7AF`).
    private static let teal256 = "\u{1B}[38;5;79m"

    /// Resolves colour capability for `stream` using this style's ``colorMode``.
    private func support(for stream: Stream) -> ColorSupport {
        Self.terminalSupport(for: stream, mode: colorMode)
    }

    /// Writes `text` followed by a newline directly to `stream` without stdio buffering.
    private func write(_ text: String, to stream: Stream) {
        let data = Data((text + "\n").utf8)
        switch stream {
        case .output:
            FileHandle.standardOutput.write(data)
        case .error:
            FileHandle.standardError.write(data)
        }
    }

    /// Returns the styled `sd-cli:` prefix.
    private static func styledPrefix(support: ColorSupport) -> String {
        support == .none ? "sd-cli:" : "\(bold)sd-cli:\(reset)"
    }

    /// Returns the styled location token (e.g. `Sources/Main.swift:12:5:`).
    private static func styledLocation(_ location: String, support: ColorSupport) -> String {
        support == .none ? location : "\(bold)\(location)\(reset)"
    }

    /// Returns the styled watch-mode timestamp token.
    private static func styledTimestamp(_ timestamp: String, support: ColorSupport) -> String {
        support == .none ? timestamp : "\(dim)\(timestamp)\(reset)"
    }

    /// Returns the styled line-number gutter (e.g. `  12 |`).
    private static func styledGutter(_ gutter: String, support: ColorSupport) -> String {
        support == .none ? gutter : "\(dim)\(gutter)\(reset)"
    }

    /// Returns the styled caret `^`.
    private static func styledCaret(support: ColorSupport) -> String {
        support == .none ? "^" : "\(boldGreen)^\(reset)"
    }

    /// Returns the styled severity keyword, or `nil` for `.info`.
    private static func styledSeverity(_ severity: Severity, support: ColorSupport) -> String? {
        let label: String
        let colour: String
        switch severity {
        case .info:
            return nil
        case .note:
            label = "note:"
            colour = boldCyan
        case .warning:
            label = "warning:"
            colour = boldMagenta
        case .error:
            label = "error:"
            colour = boldRed
        }
        return support == .none ? label : "\(colour)\(label)\(reset)"
    }

    /// Returns `text` coloured in SwiftDuet's teal when `support` allows colour.
    private static func styledMessage(_ text: String, support: ColorSupport) -> String {
        switch support {
        case .none:
            text
        case .ansi256:
            "\(teal256)\(text)\(reset)"
        case .trueColor:
            "\(tealTrueColor)\(text)\(reset)"
        }
    }

    /// Splits `text` on LF or CRLF line endings while preserving empty lines.
    private static func splitLines(_ text: String) -> [String] {
        text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }.map(String.init)
    }

    /// Expands tabs in `line` to 4 spaces and translates a 1-based UTF-8 column offset into a visual column index.
    private static func expandTabs(in line: String, utf8Column: Int?) -> (expanded: String, caretOffset: Int?) {
        let tabWidth = 4
        let targetByteOffset = utf8Column.flatMap { $0 >= 1 ? $0 - 1 : nil }
        var expanded = ""
        var byteOffset = 0
        var visualColumn = 0
        var caretOffset: Int?
        for character in line {
            if let target = targetByteOffset, caretOffset == nil, byteOffset >= target {
                caretOffset = visualColumn
            }
            if character == "\t" {
                let spaces = tabWidth - (visualColumn % tabWidth)
                expanded += String(repeating: " ", count: spaces)
                visualColumn += spaces
            }
            else {
                expanded.append(character)
                visualColumn += 1
            }
            byteOffset += character.utf8.count
        }
        if targetByteOffset != nil, caretOffset == nil {
            caretOffset = visualColumn
        }
        return (expanded, caretOffset)
    }
}
