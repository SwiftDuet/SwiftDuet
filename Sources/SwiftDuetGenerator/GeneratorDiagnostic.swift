import Foundation

/// An error found by the generator, with the place it points at.
///
/// Its description has the form compilers use, `path:line:column: error: message`, so that terminals and editors can
/// link it to the file.
package struct GeneratorDiagnostic: Hashable, CustomStringConvertible {
    /// The file the error is in, or the input that couldn't be read.
    package let path: String
    /// The line, starting at 1, or `nil` when the error is about the whole file.
    package let line: Int?
    /// The column, starting at 1, or `nil` when the error is about the whole file.
    package let column: Int?
    /// What's wrong.
    package let message: String

    /// Creates an error at a place in a file.
    package init(path: String, line: Int? = nil, column: Int? = nil, message: String) {
        self.path = path
        self.line = line
        self.column = column
        self.message = message
    }

    /// The error in the form `path:line:column: error: message`.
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
