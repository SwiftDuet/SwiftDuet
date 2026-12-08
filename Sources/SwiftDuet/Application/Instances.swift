import Foundation

// MARK: - LaunchArguments

/// The files and URLs that the command line gives the application on Windows and Linux, where the system opens them by
/// launching the executable with them as arguments.
enum LaunchArguments {
    /// The files and URLs that the arguments of the command line name, as a desktop's launcher or Windows's shell
    /// passes them: each argument that starts with a scheme and `://`, such as `https://`, `file://` or the
    /// application's own, `myapp://`, is a URL, and each other is the path of a file, relative to the current
    /// directory. Arguments that start with `-` are options, and are left out, except after `--`.
    ///
    /// - Parameters:
    ///   - arguments: The arguments, without the executable's path.
    ///   - currentDirectory: The directory that relative paths start from.
    /// - Returns: The files and URLs, in order.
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

/// The rules of ``Desktop/applicationID``.
enum ApplicationIdentifier {
    /// Whether an identifier is in reverse DNS, as D-Bus's bus names are, which the instances of an application use on
    /// Linux to find each other: two elements or more, separated by dots, each of ASCII letters, digits, `_` and `-`,
    /// not starting with a digit, and 255 characters at most.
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
}

// MARK: - URLScheme

/// The rules of ``Desktop/urlSchemes``.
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

/// What a later instance of an application sends its first instance on Windows: the files and URLs that it was
/// launched to open, none if it was launched to reopen the application, as a JSON array of strings.
enum InstanceMessage {
    /// The message that sends files and URLs.
    static func encode(_ urls: [URL]) -> String {
        let data = (try? JSONEncoder().encode(urls.map(\.absoluteString))) ?? Data("[]".utf8)
        return .init(decoding: data, as: UTF8.self)
    }

    /// The files and URLs of a message, or `nil` if it isn't one. A string that isn't a URL is left out.
    static func decode(_ message: String) -> [URL]? {
        guard let strings = try? JSONDecoder().decode([String].self, from: Data(message.utf8)) else {
            return nil
        }
        return strings.compactMap { URL(string: $0) }
    }
}

// MARK: - Character + ASCII

private extension Character {
    /// Whether the character is an ASCII digit, `0` to `9`.
    var isASCIIDigit: Bool {
        isASCII && isNumber
    }

    /// Whether the character is an ASCII letter or digit.
    var isASCIILetterOrDigit: Bool {
        isASCII && (isLetter || isNumber)
    }
}
