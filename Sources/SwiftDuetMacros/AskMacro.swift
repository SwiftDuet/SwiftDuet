import SwiftDuetSyntax
import SwiftSyntax
import SwiftSyntaxMacros

/// `@Ask`: synthesises the body of a method that asks the web page a question and awaits its answer.
///
/// The generated body packs parameters into an `Encodable` struct keyed by argument name and forwards the request to
/// `Window.__swiftDuetAsk(_:_:as:timeout:)`.
public struct AskMacro: BodyMacro {
    /// Default timeout in seconds when `@Ask` omits `timeout`, chosen for compatibility with all supported macOS
    /// versions. Must match the default in `Macros.swift`.
    static let defaultTimeout = "10"

    /// Generates the method body for an `@Ask` declaration.
    ///
    /// - Parameters:
    ///   - node: The `@Ask` attribute syntax.
    ///   - declaration: The annotated method declaration.
    ///   - context: Macro expansion context for reporting diagnostics.
    /// - Returns: The generated body, or a `fatalError` stub when validation fails so diagnostics stay focused on the
    /// macro errors.
    public static func expansion(
        of node: AttributeSyntax,
        providingBodyFor declaration: some DeclSyntaxProtocol & WithOptionalCodeBlockSyntax,
        in context: some MacroExpansionContext
    ) throws -> [CodeBlockItemSyntax] {
        let ask = context.reportingProblems { problems in
            AskDeclaration(
                declaration,
                attribute: node,
                isInExposedClass: context.isInsideExposedClass,
                problems: &problems
            )
        }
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
