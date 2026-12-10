import SwiftDuetSyntax
import SwiftSyntax
import SwiftSyntaxMacros

/// `@Ask`: writes the body of a method that asks the page a question and returns its answer.
///
/// The body gathers the parameters into an `Encodable` structure, whose keys are the arguments' names, and asks the
/// page through `Window.__swiftDuetAsk(_:_:as:timeout:)`.
public struct AskMacro: BodyMacro {
    /// The time limit used when the attribute doesn't give one, in seconds, which every macOS that SwiftDuet supports
    /// can pass. It must match the default in `Macros.swift`.
    static let defaultTimeout = "10"

    /// Writes the body that asks the question.
    ///
    /// - Parameters:
    ///   - node: The `@Ask` attribute.
    ///   - declaration: The method the attribute is attached to.
    ///   - context: The context in which to report errors.
    /// - Returns: The method's body. When the method isn't valid, a body that stops the application, so that the only
    /// errors are the macro's own.
    public static func expansion(
        of node: AttributeSyntax,
        providingBodyFor declaration: some DeclSyntaxProtocol & WithOptionalCodeBlockSyntax,
        in context: some MacroExpansionContext
    ) throws -> [CodeBlockItemSyntax] {
        var problems: [SyntaxProblem] = []
        let ask = AskDeclaration(
            declaration,
            attribute: node,
            isInExposedClass: context.isInsideExposedClass,
            problems: &problems
        )
        context.report(problems)
        guard let ask else {
            return ["Swift.fatalError(\"invalid @Ask method\")"]
        }
        let fields = ask.parameters.map { "    let `\($0.key)`: \($0.typeText)\n" }.joined()
        let arguments = ask.parameters.map { "\(label($0.key)): \($0.internalName)" }.joined(separator: ", ")
        let timeout = ask.timeout?.description ?? defaultTimeout
        return [
            "nonisolated struct __SwiftDuetArguments: Encodable {\n\(raw: fields)}",
            """
            return try await self.__swiftDuetAsk(\
            \(raw: literal(ask.javaScriptName)), \
            __SwiftDuetArguments(\(raw: arguments)), \
            timeout: \(raw: timeout))
            """,
        ]
    }

    /// The argument label for `key` in a call, escaped only where Swift requires it.
    private static func label(_ key: String) -> String {
        ["inout", "var", "let"].contains(key) ? "`\(key)`" : key
    }
}
