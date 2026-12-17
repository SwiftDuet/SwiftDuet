import Foundation
import SwiftSyntax

/// Extracts doc comments from Swift declarations for forwarding into generated bindings.
enum Documentation {
    /// Returns the combined doc comment (`///` or `/** … */`) immediately preceding `node`, or `nil` if none exists.
    ///
    /// Preserves relative indentation with comment delimiters stripped.
    static func of(_ node: some SyntaxProtocol) -> String? {
        var lines: [String] = []
        for piece in node.leadingTrivia {
            switch piece {
            case let .docLineComment(text):
                var line = text.dropFirst(3)
                if line.first == " " {
                    line = line.dropFirst()
                }
                lines.append(String(line))
            case let .docBlockComment(text):
                lines += blockLines(text)
            case .lineComment, .blockComment:
                lines = []
            case let .newlines(count) where count > 1, let .carriageReturnLineFeeds(count) where count > 1:
                lines = []
            default:
                continue
            }
        }
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            lines.removeLast()
        }
        while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            lines.removeFirst()
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Extracts lines from a `/** … */` block comment without delimiters or leading `*` prefixes.
    private static func blockLines(_ text: String) -> [String] {
        let body = text.dropFirst(3).dropLast(2)
        return body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { line in
            var line = line.drop { $0 == " " || $0 == "\t" }
            if line.first == "*" {
                line = line.dropFirst()
                if line.first == " " {
                    line = line.dropFirst()
                }
            }
            return String(line)
        }
    }
}
