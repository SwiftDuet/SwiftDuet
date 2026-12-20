import Foundation
#if os(Windows)
    import WinSDK
#endif

/// The look of sd-cli's own messages, #5CCABF on #1F0D04, which sets them apart from what other tools print around
/// them.
///
/// Colours are used only when the stream goes to a terminal, and not when `NO_COLOR` is set. Terminals that say they
/// show 24-bit colour in `COLORTERM`, and the Windows console, get the exact colours; the others, the nearest of the
/// 256 that every terminal shows.
enum ConsoleStyle {
    /// A stream that sd-cli writes to.
    enum Stream {
        /// Standard output.
        case output
        /// Standard error.
        case error
    }

    /// Prints a message of sd-cli's own to `stream`, in its colours if `stream` shows them.
    static func print(_ text: String, to stream: Stream = .output) {
        let line = styled(text, for: stream)
        switch stream {
        case .output: Swift.print(line)
        case .error: FileHandle.standardError.write(Data((line + "\n").utf8))
        }
    }

    /// Returns `text` in sd-cli's colours if `stream` shows them, and as it is otherwise.
    ///
    /// Each line is coloured on its own, so that the background doesn't run past its end.
    static func styled(_ text: String, for stream: Stream) -> String {
        guard let colours = stream == .output ? outputColours : errorColours else {
            return text
        }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? "" : "\(colours) \($0) \(reset)" }
            .joined(separator: "\n")
    }

    /// The sequence that puts the terminal back to its own colours.
    private static let reset = "\u{1B}[0m"

    /// The sequence that colours standard output, or `nil` if it shows no colours.
    private static let outputColours = colours(for: .output)

    /// The sequence that colours standard error, or `nil` if it shows no colours.
    private static let errorColours = colours(for: .error)

    /// Returns the sequence that colours `stream`, or `nil` if it shows no colours.
    private static func colours(for stream: Stream) -> String? {
        let environment = ProcessInfo.processInfo.environment
        if let noColour = environment["NO_COLOR"], !noColour.isEmpty {
            return nil
        }
        #if os(Windows)
            // The console shows the sequences only once they're turned on, which fails before Windows 10, or when the
            // stream isn't a console.
            let handle = GetStdHandle(stream == .output ? STD_OUTPUT_HANDLE : STD_ERROR_HANDLE)
            var mode: DWORD = 0
            guard GetConsoleMode(handle, &mode),
                  SetConsoleMode(handle, mode | DWORD(ENABLE_VIRTUAL_TERMINAL_PROCESSING)) else {
                return nil
            }
            let showsTrueColour = true
        #else
            guard environment["TERM"] != "dumb",
                  isatty(stream == .output ? STDOUT_FILENO : STDERR_FILENO) == 1 else {
                return nil
            }
            let showsTrueColour = ["truecolor", "24bit"].contains(environment["COLORTERM"]?.lowercased())
        #endif
        // 79 is #5FD7AF; 233, #121212.
        return showsTrueColour ? "\u{1B}[38;2;92;202;191;48;2;31;13;4m" : "\u{1B}[38;5;79;48;5;233m"
    }
}
