import SwiftSyntax

/// Parsed syntax representation of an `@Invocable` method.
package struct InvocableDeclaration {
    /// The `@Invocable` attribute.
    package let attribute: AttributeSyntax
    /// Underlying method declaration.
    package let function: FunctionDeclSyntax
    /// Method name as written in Swift (preserving backticks if present).
    package let name: String
    /// Exposed JavaScript method name.
    package let javaScriptName: String
    /// Method parameters in declaration order.
    package let parameters: [ParameterDeclaration]
    /// Argument passing style in JavaScript.
    package let style: JavaScriptArgumentsStyle
    /// Whether the method throws.
    package let isThrowing: Bool
    /// Return type syntax, or `nil` for `Void` methods (preserved for source-accurate diagnostics).
    package let returnType: TypeSyntax?

    /// Whether the method returns a value.
    package var returnsValue: Bool {
        returnType != nil
    }

    /// Method signature with parameter labels, such as `click(direction:)`.
    package var signature: String {
        MethodRules.signature(name: name, parameters: parameters)
    }

    /// Parses an `@Invocable` method declaration.
    ///
    /// - Parameters:
    ///   - declaration: Declaration annotated with `@Invocable`.
    ///   - attribute: The `@Invocable` attribute syntax.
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
            problems.append(SyntaxProblem(
                declaration,
                "invocableNotFunction",
                "@Invocable can only be applied to a method"
            ))
            return nil
        }
        let count = problems.count
        let parameters = MethodRules.parameters(of: function, macro: "Invocable", problems: &problems)
        let effects = function.signature.effectSpecifiers
        if let async = effects?.asyncSpecifier {
            problems.append(SyntaxProblem(
                async,
                "invocableAsync",
                "@Invocable methods must be synchronous; change the state and start a 'Task' for asynchronous work"
            ))
        }
        if isInExposedClass == false {
            problems.append(SyntaxProblem(
                attribute,
                "invocableOutsideExposed",
                "@Invocable can only be used in the body of an @Exposed class"
            ))
        }
        let javaScriptName = MethodRules.javaScriptName(
            of: function,
            attribute: attribute,
            macro: "Invocable",
            problems: &problems
        )
        let style = JavaScriptArgumentsStyle.read(from: attribute, problems: &problems)
        guard problems.count == count, let javaScriptName, let style else {
            return nil
        }

        self.attribute = attribute
        self.function = function
        name = function.name.trimmed.text
        self.javaScriptName = javaScriptName
        self.parameters = parameters
        self.style = style
        isThrowing = effects?.throwsClause != nil
        returnType = function.signature.returnClause.flatMap { clause in
            let text = clause.type.trimmedDescription
            return text == "Void" || text == "()" ? nil : clause.type
        }
    }
}
