import SwiftSyntax

/// The optional string given as the first, unlabelled argument of an attribute.
///
/// It is the JavaScript name in `@Tell`, `@Invocable` and `@Ask`, and the output path in `@Exposed`.
package struct StringArgument {
    /// The text written in the attribute, if any.
    package let value: String?
    /// The syntax of the argument, to point problems at.
    package let node: Syntax?
    /// Whether the argument could be read.
    package let isValid: Bool

    /// Reads the first unlabelled argument of `attribute`.
    ///
    /// - Parameters:
    ///   - attribute: The attribute to read.
    ///   - subject: What the argument is, for the problem's message, such as "the JavaScript name".
    ///   - problems: Where to add a problem when the argument isn't a string literal without interpolation.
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
