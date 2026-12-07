import SwiftSyntax

/// A class marked with `@Exposed`, with the members it exposes, as read from its syntax.
package struct ExposedDeclaration {
    /// The `@Exposed` attribute.
    package let attribute: AttributeSyntax
    /// The class's declaration.
    package let classDecl: ClassDeclSyntax
    /// The class's name, without backticks.
    package let name: String
    /// The path of the file to generate, as written in `@Exposed("…")`, or `nil` when there is none.
    package let path: String?
    /// The class's superclass, the first type of its inheritance clause, still part of the file's syntax tree, so that
    /// errors can point at it.
    package let superclass: TypeSyntax
    /// The `@Tell` properties, in order.
    package let tells: [TellDeclaration]
    /// The `@Invocable` methods, in order.
    package let invocables: [InvocableDeclaration]
    /// The `@Ask` methods, in order.
    package let asks: [AskDeclaration]

    /// Reads an `@Exposed` class and its members.
    ///
    /// Invalid members are left out. The problems of each member are only added when `includesMemberProblems` is true;
    /// the macros leave them out, because each member's own macro reports them.
    ///
    /// - Parameters:
    ///   - declaration: The declaration the attribute is attached to.
    ///   - attribute: The `@Exposed` attribute.
    ///   - includesMemberProblems: Whether to add the problems of each member.
    ///   - problems: Where to add the problems found.
    /// - Returns: `nil` if the declaration can't be exposed, in which case at least one problem was added.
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
                    problems.append(SyntaxProblem(
                        attribute,
                        "repeatedInvocableName",
                        "another @Invocable method of '\(className)' already has the JavaScript name "
                            + "'\(invocable.javaScriptName)'; give one of them its own name with @Invocable(\"name\")"
                    ))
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
                    problems.append(SyntaxProblem(
                        attribute,
                        "repeatedAskName",
                        "another @Ask method of '\(className)' already has the JavaScript name "
                            + "'\(ask.javaScriptName)'; give one of them its own name with @Ask(\"name\")"
                    ))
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
