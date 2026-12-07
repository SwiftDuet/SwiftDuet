import SwiftSyntax

/// A method marked with `@Invocable`, as read from its syntax.
package struct InvocableDeclaration {
    /// The `@Invocable` attribute.
    package let attribute: AttributeSyntax
    /// The method's declaration.
    package let function: FunctionDeclSyntax
    /// The method's name, as written in code (with backticks, if any).
    package let name: String
    /// The name in JavaScript.
    package let javaScriptName: String
    /// The method's parameters, in order.
    package let parameters: [ParameterDeclaration]
    /// How the arguments look in JavaScript.
    package let style: JavaScriptArgumentsStyle
    /// Whether the method throws.
    package let isThrowing: Bool
    /// The type the method returns, or `nil` when it returns nothing. It's still part of the file's syntax tree, so
    /// that errors can point at it.
    package let returnType: TypeSyntax?

    /// Whether the method returns a value.
    package var returnsValue: Bool {
        returnType != nil
    }

    /// The method's name with its labels, such as `click(direction:)`.
    package var signature: String {
        MethodRules.signature(name: name, parameters: parameters)
    }

    /// Reads an `@Invocable` method.
    ///
    /// - Parameters:
    ///   - declaration: The declaration the attribute is attached to.
    ///   - attribute: The `@Invocable` attribute.
    ///   - isInExposedClass: Whether the declaration is in the body of an `@Exposed` class, or `nil` not to check.
    ///   - problems: Where to add the problems found.
    /// - Returns: `nil` if the method isn't valid, in which case at least one problem was added.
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
