import SwiftSyntax

/// A mistake found while reading a SwiftDuet declaration.
///
/// The macros report it as a compile-time error, and `sd-cli generate` as an error with the file, line and column.
package struct SyntaxProblem {
    /// The syntax the problem points at.
    package let node: Syntax
    /// An identifier for the kind of problem, such as `tellNotVar`.
    package let id: String
    /// The message shown to the developer.
    package let message: String

    /// Creates a problem at `node`.
    package init(_ node: some SyntaxProtocol, _ id: String, _ message: String) {
        self.node = Syntax(node)
        self.id = id
        self.message = message
    }
}
