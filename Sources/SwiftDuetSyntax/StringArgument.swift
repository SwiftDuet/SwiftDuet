import SwiftSyntax

/// Optional unlabelled leading string literal argument on an attribute.
///
/// Represents the custom JavaScript name in `@Tell`, `@Invocable`, and `@Ask`, or the output path in `@Exposed`.
package struct StringArgument {
    /// Literal string value, if present.
    package let value: String?
    /// Argument expression syntax, used as a diagnostic anchor.
    package let node: Syntax?
    /// Whether the argument parsed successfully (or was omitted).
    package let isValid: Bool

    /// Parses the leading unlabelled string argument from `attribute`.
    ///
    /// - Parameters:
    ///   - attribute: Target attribute syntax.
    ///   - subject: Human-readable label used in diagnostics (such as `"the JavaScript name"`).
    ///   - problems: Diagnostics array populated when the argument is not a non-interpolated string literal.
    package init(_ attribute: AttributeSyntax, subject: String, problems: inout [SyntaxProblem]) {
        guard case let .argumentList(arguments) = attribute.arguments,
              let argument = arguments.first,
              argument.label == nil else {
            value = nil
            node = nil
            isValid = true
            return
        }
        node = Syntax(argument.expression)
        guard let literal = argument.expression.as(StringLiteralExprSyntax.self),
              literal.segments.count == 1,
              case let .stringSegment(segment) = literal.segments.first else {
            problems.append(SyntaxProblem(argument.expression, "nameNotLiteral", "\(subject) must be a string literal"))
            value = nil
            isValid = false
            return
        }
        value = segment.content.text
        isValid = true
    }
}
