import SwiftSyntax

/// Parsed syntax representation of an `@Exposed` class and its exposed members.
package struct ExposedDeclaration {
    /// The `@Exposed` attribute.
    package let attribute: AttributeSyntax
    /// Underlying class declaration.
    package let classDecl: ClassDeclSyntax
    /// Unescaped class name.
    package let name: String
    /// Generated output path from `@Exposed("…")`, or `nil` if omitted.
    package let path: String?
    /// Superclass type syntax (first inherited type), preserved for source-accurate diagnostics.
    package let superclass: TypeSyntax
    /// `@Tell` properties in declaration order.
    package let tells: [TellDeclaration]
    /// `@Invocable` methods in declaration order.
    package let invocables: [InvocableDeclaration]
    /// `@Ask` methods in declaration order.
    package let asks: [AskDeclaration]

    /// Parses an `@Exposed` class declaration and its exposed members.
    ///
    /// Invalid members are skipped. Member diagnostics are appended only when `includesMemberProblems` is `true`
    /// (macros disable this because each member's macro already reports its own diagnostics).
    ///
    /// - Parameters:
    ///   - declaration: Declaration group annotated with `@Exposed`.
    ///   - attribute: The `@Exposed` attribute syntax.
    ///   - includesMemberProblems: Whether to collect diagnostics from individual members.
    ///   - problems: Diagnostics array populated with any syntax errors.
    /// - Returns: `nil` if the class cannot be exposed (at least one diagnostic added to `problems`).
    package init?(
        _ declaration: some DeclGroupSyntax,
        attribute: AttributeSyntax,
        includesMemberProblems: Bool,
        problems: inout [SyntaxProblem]
    ) {
        guard let classDecl = declaration.as(ClassDeclSyntax.self) else {
            problems.append(SyntaxProblem(
                attribute,
                "exposedNotClass",
                "@Exposed can only be applied to a class that inherits from Window"
            ))
            return nil
        }
        guard let superclass = classDecl.inheritanceClause?.inheritedTypes.first?.type else {
            problems.append(SyntaxProblem(
                attribute,
                "exposedNoSuperclass",
                "an @Exposed class must inherit from Window"
            ))
            return nil
        }
        let pathArgument = StringArgument(attribute, subject: "the path of @Exposed", problems: &problems)
        guard pathArgument.isValid else {
            return nil
        }
        if let path = pathArgument.value, path.isEmpty || path.hasSuffix("/") {
            problems.append(SyntaxProblem(
                pathArgument.node ?? Syntax(attribute),
                "exposedPath",
                "the path of @Exposed must name a file, such as \"../Web/MainWindow.ts\""
            ))
            return nil
        }

        let className = classDecl.name.bareName
        var tells: [TellDeclaration] = []
        var invocables: [InvocableDeclaration] = []
        var asks: [AskDeclaration] = []
        var tellNames: Set<String> = []
        var invocableNames: Set<String> = []
        var askNames: Set<String> = []

        /// The problem of a method whose JavaScript name another one exposed with the same macro already has.
        func repeatedMethodName(_ name: String, macro: String, at attribute: AttributeSyntax) -> SyntaxProblem {
            SyntaxProblem(
                attribute,
                "repeated\(macro)Name",
                "another @\(macro) method of '\(className)' already has the JavaScript name '\(name)'; give one of "
                    + "them its own name with @\(macro)(\"name\")"
            )
        }

        for member in classDecl.memberBlock.members {
            var memberProblems: [SyntaxProblem] = []
            defer {
                if includesMemberProblems {
                    problems += memberProblems
                }
            }
            let decl = member.decl
            if let variable = decl.as(VariableDeclSyntax.self),
               let attribute = variable.attributes.first(named: "Tell") {
                guard let tell = TellDeclaration(
                    variable,
                    attribute: attribute,
                    isInExposedClass: nil,
                    problems: &memberProblems
                ) else {
                    continue
                }
                guard tellNames.insert(tell.javaScriptName).inserted else {
                    problems.append(SyntaxProblem(
                        attribute,
                        "repeatedTellName",
                        "another @Tell property of '\(className)' already has the JavaScript name '\(tell.javaScriptName)'"
                    ))
                    continue
                }
                tells.append(tell)
            }
            else if let function = decl.as(FunctionDeclSyntax.self),
                    let attribute = function.attributes.first(named: "Invocable") {
                guard let invocable = InvocableDeclaration(
                    function,
                    attribute: attribute,
                    isInExposedClass: nil,
                    problems: &memberProblems
                ) else {
                    continue
                }
                guard invocableNames.insert(invocable.javaScriptName).inserted else {
                    problems.append(repeatedMethodName(invocable.javaScriptName, macro: "Invocable", at: attribute))
                    continue
                }
                invocables.append(invocable)
            }
            else if let function = decl.as(FunctionDeclSyntax.self),
                    let attribute = function.attributes.first(named: "Ask") {
                guard let ask = AskDeclaration(
                    function,
                    attribute: attribute,
                    isInExposedClass: nil,
                    problems: &memberProblems
                ) else {
                    continue
                }
                guard askNames.insert(ask.javaScriptName).inserted else {
                    problems.append(repeatedMethodName(ask.javaScriptName, macro: "Ask", at: attribute))
                    continue
                }
                asks.append(ask)
            }
        }

        self.attribute = attribute
        self.classDecl = classDecl
        name = className
        path = pathArgument.value
        self.superclass = superclass
        self.tells = tells
        self.invocables = invocables
        self.asks = asks
    }
}
