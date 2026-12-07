import SwiftSyntax

/// A method marked with `@Ask`, as read from its syntax: a question that Swift asks the page.
package struct AskDeclaration {
    /// The `@Ask` attribute.
    package let attribute: AttributeSyntax
    /// The method's declaration.
    package let function: FunctionDeclSyntax
    /// The method's name, as written in code (with backticks, if any).
    package let name: String
    /// The question's name in JavaScript.
    package let javaScriptName: String
    /// The question's arguments: the method's parameters, in order.
    package let parameters: [ParameterDeclaration]
    /// How the arguments look to the page's handler.
    package let style: JavaScriptArgumentsStyle
    /// The type of the answer: the method's return type, still part of the file's syntax tree, so that errors can point
    /// at it.
    package let answerType: TypeSyntax
    /// The time limit written in the attribute, or `nil` when it's left out.
    package let timeout: ExprSyntax?

    /// The method's name with its labels, such as `confirm(title:)`.
    package var signature: String {
        MethodRules.signature(name: name, parameters: parameters)
    }

    /// Reads an `@Ask` method.
    ///
    /// - Parameters:
    ///   - declaration: The declaration the attribute is attached to.
    ///   - attribute: The `@Ask` attribute.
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
        let returnType = function.signature.returnClause?.type
        let returnText = returnType?.trimmedDescription
        if returnText == nil || returnText == "Void" || returnText == "()" {
            problems.append(SyntaxProblem(
                function.signature,
                "askNoAnswer",
                "@Ask methods must return the type of the answer"
            ))
        }
        if isInExposedClass == false {
            problems.append(SyntaxProblem(
                attribute,
                "askOutsideExposed",
                "@Ask can only be used in the body of an @Exposed class"
            ))
        }
        let javaScriptName = MethodRules.javaScriptName(
            of: function,
            attribute: attribute,
            macro: "Ask",
            problems: &problems
        )
        let style = JavaScriptArgumentsStyle.read(from: attribute, problems: &problems)
        guard problems.count == count, let javaScriptName, let style, let returnType else {
            return nil
        }

        self.attribute = attribute
        self.function = function
        name = function.name.trimmed.text
        self.javaScriptName = javaScriptName
        self.parameters = parameters
        self.style = style
        answerType = returnType
        timeout = attribute.argument(labelled: "timeout")?.expression.trimmed
    }
}
