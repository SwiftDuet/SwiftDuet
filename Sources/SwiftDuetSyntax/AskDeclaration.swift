import SwiftSyntax

/// Parsed syntax representation of an `@Ask` method asking the web page a question.
package struct AskDeclaration {
    /// The `@Ask` attribute.
    package let attribute: AttributeSyntax
    /// Underlying method declaration.
    package let function: FunctionDeclSyntax
    /// Method name as written in Swift (preserving backticks if present).
    package let name: String
    /// Question name in JavaScript.
    package let javaScriptName: String
    /// Question arguments (method parameters in order).
    package let parameters: [ParameterDeclaration]
    /// Argument style presented to the page's handler.
    package let style: JavaScriptArgumentsStyle
    /// Expected answer type (method return type syntax preserved for accurate diagnostics).
    package let answerType: TypeSyntax
    /// Timeout expression written in the attribute, or `nil` if omitted.
    package let timeout: ExprSyntax?

    /// Method signature with parameter labels, such as `confirm(title:)`.
    package var signature: String {
        MethodRules.signature(name: name, parameters: parameters)
    }

    /// Parses an `@Ask` method declaration.
    ///
    /// - Parameters:
    ///   - declaration: Declaration annotated with `@Ask`.
    ///   - attribute: The `@Ask` attribute syntax.
    ///   - isInExposedClass: Whether the enclosing declaration is an `@Exposed` class body, or `nil` to skip that
    /// check.
    ///   - problems: Diagnostics array populated with any syntax errors.
    /// - Returns: `nil` if validation fails (at least one diagnostic added to `problems`).
    package init?(
        _ declaration: some DeclSyntaxProtocol,
        attribute: AttributeSyntax,
        isInExposedClass: Bool?,
        problems: inout [SyntaxProblem]
    ) {
        guard let function = declaration.as(FunctionDeclSyntax.self) else {
            problems.append(SyntaxProblem(declaration, "askNotFunction", "@Ask can only be applied to a method"))
            return nil
        }
        let count = problems.count
        if let body = function.body {
            problems.append(SyntaxProblem(body, "askBody", "@Ask methods have no body; the macro writes it"))
        }
        let parameters = MethodRules.parameters(of: function, macro: "Ask", problems: &problems)
        let effects = function.signature.effectSpecifiers
        let thrownType = effects?.throwsClause?.type?.trimmedDescription
        if effects?.asyncSpecifier == nil || (thrownType != "AskError" && thrownType != "SwiftDuet.AskError") {
            problems.append(SyntaxProblem(
                function.signature,
                "askEffects",
                "@Ask methods must be 'async throws(AskError)'"
            ))
        }
        let answerType = function.valueType
        if answerType == nil {
            problems.append(SyntaxProblem(
                function.signature,
                "askNoAnswer",
                "@Ask methods must return the type of the answer"
            ))
        }
        MemberRules.checkPlace(
            of: attribute,
            macro: "Ask",
            isInExposedClass: isInExposedClass,
            problems: &problems
        )
        let javaScriptName = JavaScriptName.read(
            from: attribute,
            default: function.name.bareName,
            macro: "Ask",
            problems: &problems
        )
        let style = JavaScriptArgumentsStyle.read(from: attribute, problems: &problems)
        guard problems.count == count, let javaScriptName, let style, let answerType else {
            return nil
        }

        self.attribute = attribute
        self.function = function
        name = function.name.trimmed.text
        self.javaScriptName = javaScriptName
        self.parameters = parameters
        self.style = style
        self.answerType = answerType
        timeout = attribute.argument(labelled: "timeout")?.expression.trimmed
    }
}
