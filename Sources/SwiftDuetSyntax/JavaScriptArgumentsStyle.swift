import SwiftSyntax

/// How the arguments of an `@Invocable` method, or of an `@Ask` question, look in JavaScript.
///
/// Mirrors `JavaScriptArguments` in the SwiftDuet module, which is what developers write.
package enum JavaScriptArgumentsStyle: String {
    /// One JavaScript parameter per Swift parameter, in order.
    case positional
    /// A single object whose keys are the arguments' names.
    case object

    /// Reads the `arguments:` argument of `attribute`, which is `.positional` when it's absent.
    ///
    /// - Parameters:
    ///   - attribute: The `@Invocable` or `@Ask` attribute.
    ///   - problems: Where to add a problem when the value isn't `.positional` or `.object`.
    /// - Returns: The style, or `nil` if the argument is invalid.
    package static func read(from attribute: AttributeSyntax, problems: inout [SyntaxProblem]) -> Self? {
        guard let argument = attribute.argument(labelled: "arguments") else {
            return .positional
        }
        guard let member = argument.expression.as(MemberAccessExprSyntax.self),
              let style = Self(rawValue: member.declName.baseName.text) else {
            problems.append(SyntaxProblem(
                argument.expression,
                "argumentsStyle",
                "'arguments:' must be '.positional' or '.object'"
            ))
            return nil
        }
        return style
    }
}
