import Foundation

/// A diagnostic reported by the generator with an optional source location.
///
/// Formats as `path:line:column: error: message` so terminals and editors can link directly to the source line.
package struct GeneratorDiagnostic: Hashable, CustomStringConvertible {
    /// Path to the offending source file or unreadable input.
    package let path: String
    /// 1-based line number, or `nil` for whole-file diagnostics.
    package let line: Int?
    /// 1-based column number, or `nil` for whole-file diagnostics.
    package let column: Int?
    /// Diagnostic description.
    package let message: String

    /// Creates a generator diagnostic.
    package init(path: String, line: Int? = nil, column: Int? = nil, message: String) {
        self.path = path
        self.line = line
        self.column = column
        self.message = message
    }

    /// Formatted diagnostic string (`path:line:column: error: message`).
    package var description: String {
        var location = path
        if let line {
            location += ":\(line)"
            if let column {
                location += ":\(column)"
            }
        }
        return "\(location): error: \(message)"
    }
}
