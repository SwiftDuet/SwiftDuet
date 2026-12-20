import Foundation

// MARK: - LaunchArguments

/// Parses command-line files and URLs on Windows and Linux, where the OS launches the executable with arguments when
/// opening items.
enum LaunchArguments {
    /// The files and URLs on this process's own command line.
    static var urls: [URL] {
        urls(
            fromArguments: Array(CommandLine.arguments.dropFirst()),
            currentDirectory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        )
    }

    /// Extracts URLs and resolved file paths from command-line `arguments` (excluding executable path).
    ///
    /// Arguments starting with `<scheme>://` (such as `https://`, `file://`, or `myapp://`) are treated as URLs; other
    /// arguments are resolved as file paths relative to `currentDirectory`. Leading option flags starting with `-` are
    /// skipped until `--`.
    ///
    /// - Parameters:
    ///   - arguments: Command-line arguments excluding the executable path.
    ///   - currentDirectory: Working directory used to resolve relative file paths.
    /// - Returns: Parsed URLs and file URLs in argument order.
    static func urls(fromArguments arguments: [String], currentDirectory: URL) -> [URL] {
        var urls: [URL] = []
        var areOptionsOver = false
        for argument in arguments where !argument.isEmpty {
            if !areOptionsOver, argument == "--" {
                areOptionsOver = true
                continue
            }
            if !areOptionsOver, argument.hasPrefix("-") {
                continue
            }
            if let url = URL(string: argument), let scheme = url.scheme,
               argument.dropFirst(scheme.count).hasPrefix("://") {
                urls.append(url)
            }
            else {
                urls.append(URL(fileURLWithPath: argument, relativeTo: currentDirectory).standardizedFileURL)
            }
        }
        return urls
    }
}

// MARK: - ApplicationIdentifier

/// Validation rules for ``Desktop/applicationID``.
enum ApplicationIdentifier {
    /// Returns whether `identifier` is a valid reverse-DNS D-Bus-compatible name (at least two dot-separated non-empty
    /// components of ASCII letters, digits, `_`, or `-`, not starting with a digit, and at most 255 bytes).
    static func isValid(_ identifier: String) -> Bool {
        guard identifier.utf8.count <= 255 else {
            return false
        }
        let elements = identifier.split(separator: ".", omittingEmptySubsequences: false)
        return elements.count >= 2 && elements.allSatisfy { element in
            guard let first = element.first, !first.isASCIIDigit else {
                return false
            }
            return element.allSatisfy { $0.isASCIILetterOrDigit || $0 == "_" || $0 == "-" }
        }
    }

    /// Says, for a message, why `identifier`, which is `nil` or not valid, can't be used.
    static func problem(with identifier: String?) -> String {
        identifier.map { "\"\($0)\" isn't an identifier in reverse DNS" } ?? "it's nil"
    }
}

// MARK: - URLScheme

/// Validation rules for ``Desktop/urlSchemes``.
enum URLScheme {
    /// Whether a scheme is one that RFC 3986 allows: an ASCII letter, followed by ASCII letters, digits, `+`, `-` and
    /// `.`.
    static func isValid(_ scheme: String) -> Bool {
        guard let first = scheme.first, first.isASCII, first.isLetter else {
            return false
        }
        return scheme.allSatisfy { $0.isASCIILetterOrDigit || $0 == "+" || $0 == "-" || $0 == "." }
    }
}

// MARK: - InstanceMessage

/// Encodes and decodes the JSON URL-list payload forwarded by a secondary instance to the primary instance on Windows
/// (or an empty array when launched simply to reopen the application).
enum InstanceMessage {
    /// Encodes `urls` into the JSON payload sent to the primary instance.
    static func encode(_ urls: [URL]) -> String {
        let data = (try? JSONEncoder().encode(urls.map(\.absoluteString))) ?? Data("[]".utf8)
        return .init(decoding: data, as: UTF8.self)
    }

    /// Decodes a JSON array of URL strings, discarding malformed entries or returning `nil` if invalid JSON.
    static func decode(_ message: String) -> [URL]? {
        guard let strings = try? JSONDecoder().decode([String].self, from: Data(message.utf8)) else {
            return nil
        }
        return strings.compactMap { URL(string: $0) }
    }
}

// MARK: - Character + ASCII

private extension Character {
    /// Whether the character is an ASCII digit (`0`–`9`).
    var isASCIIDigit: Bool {
        isASCII && isNumber
    }

    /// Whether the character is an ASCII letter or digit.
    var isASCIILetterOrDigit: Bool {
        isASCII && (isLetter || isNumber)
    }
}
