import SwiftSyntax

/// Argument passing style for `@Invocable` methods and `@Ask` questions in generated JavaScript.
///
/// Mirrors `SwiftDuet.JavaScriptArguments`.
package enum JavaScriptArgumentsStyle: String {
    /// One JavaScript parameter per Swift parameter, in declaration order.
    case positional
    /// A single object parameter keyed by argument name.
    case object

    /// Parses the `arguments:` parameter of `attribute`, defaulting to `.positional` if omitted.
    ///
    /// - Parameters:
    ///   - attribute: `@Invocable` or `@Ask` attribute syntax.
    ///   - problems: Diagnostics array populated if the argument is not `.positional` or `.object`.
    /// - Returns: Parsed style, or `nil` if invalid.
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
