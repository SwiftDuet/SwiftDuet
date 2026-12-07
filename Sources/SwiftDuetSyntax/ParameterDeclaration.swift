import SwiftSyntax

/// A parameter of an `@Invocable` or `@Ask` method, as read from its syntax.
package struct ParameterDeclaration {
    /// The argument's name in the JSON object: the label, or the internal name when the label is `_`.
    package let key: String
    /// The label used when calling the method, as written, or `nil` when it is `_`.
    package let label: String?
    /// The name the parameter has inside the method's body, as written.
    package let internalName: String
    /// The parameter's type, still part of the file's syntax tree, so that errors can point at it.
    package let type: TypeSyntax
    /// The parameter's syntax.
    package let syntax: FunctionParameterSyntax

    /// The parameter's type, as written.
    package var typeText: String {
        type.trimmedDescription
    }
}

// MARK: - MethodRules

/// The rules that `@Invocable` and `@Ask` methods share.
enum MethodRules {
    /// Checks that `function` is neither static nor generic, and reads its parameters.
    ///
    /// - Parameters:
    ///   - function: The method.
    ///   - macro: The macro's name, such as `Invocable`, for the problems' messages and identifiers.
    ///   - problems: Where to add the problems found.
    /// - Returns: The parameters, in order. They are only usable if no problem was added.
    static func parameters(
        of function: FunctionDeclSyntax,
        macro: String,
        problems: inout [SyntaxProblem]
    ) -> [ParameterDeclaration] {
        let prefix = macro.prefix(1).lowercased() + macro.dropFirst()
        if function.modifiers.contains(.static) || function.modifiers.contains(.class) {
            problems.append(SyntaxProblem(
                function.name,
                prefix + "Static",
                "@\(macro) cannot be applied to a static method"
            ))
        }
        if let generics = function.genericParameterClause {
            problems.append(SyntaxProblem(
                generics,
                prefix + "Generic",
                "@\(macro) cannot be applied to a generic method"
            ))
        }

        var parameters: [ParameterDeclaration] = []
        var keys: Set<String> = []
        for parameter in function.signature.parameterClause.parameters {
            if let ellipsis = parameter.ellipsis {
                problems.append(SyntaxProblem(
                    ellipsis,
                    prefix + "Variadic",
                    "@\(macro) methods cannot have variadic parameters"
                ))
            }
            if let defaultValue = parameter.defaultValue {
                problems.append(SyntaxProblem(
                    defaultValue,
                    prefix + "Default",
                    "@\(macro) methods cannot have parameters with default values"
                ))
            }
            if let attributed = parameter.type.as(AttributedTypeSyntax.self),
               attributed.specifiers.contains(where: { $0.trimmedDescription == "inout" }) {
                problems.append(SyntaxProblem(
                    parameter.type,
                    prefix + "Inout",
                    "@\(macro) methods cannot have 'inout' parameters"
                ))
            }
            if OpaqueTypeFinder.containsOpaqueType(parameter.type) {
                problems.append(SyntaxProblem(
                    parameter.type,
                    prefix + "Generic",
                    "@\(macro) cannot be applied to a generic method"
                ))
            }

            let label = parameter.firstName.tokenKind == .wildcard ? nil : parameter.firstName.bareName
            let key = label ?? parameter.secondName.map(\.bareName) ?? "_"
            if key == "_" {
                problems.append(SyntaxProblem(parameter, prefix + "Unnamed", "@\(macro) parameters must have a name"))
            }
            else if !keys.insert(key).inserted {
                problems.append(SyntaxProblem(
                    parameter,
                    prefix + "RepeatedKey",
                    "two parameters of this method use the argument name '\(key)'"
                ))
            }
            parameters.append(ParameterDeclaration(
                key: key,
                label: label.map { _ in parameter.firstName.trimmed.text },
                internalName: (parameter.secondName ?? parameter.firstName).trimmed.text,
                type: parameter.type,
                syntax: parameter
            ))
        }
        return parameters
    }

    /// The method's name with its labels, such as `click(direction:)`.
    static func signature(name: String, parameters: [ParameterDeclaration]) -> String {
        name.trimmingBackticks + "(" + parameters.map { ($0.label?.trimmingBackticks ?? "_") + ":" }.joined() + ")"
    }

    /// Reads the JavaScript name of a method: the one given in `attribute`, or the method's own.
    ///
    /// - Returns: The name, or `nil` if it can't be used, in which case a problem was added.
    static func javaScriptName(
        of function: FunctionDeclSyntax,
        attribute: AttributeSyntax,
        macro: String,
        problems: inout [SyntaxProblem]
    ) -> String? {
        let prefix = macro.prefix(1).lowercased() + macro.dropFirst()
        let argument = StringArgument(attribute, subject: "the JavaScript name", problems: &problems)
        guard argument.isValid else {
            return nil
        }
        let name = argument.value ?? function.name.bareName
        if let problem = JavaScriptName.problem(with: name) {
            let hint = argument.value == nil ? "; give it another name with @\(macro)(\"name\")" : ""
            problems.append(SyntaxProblem(argument.node ?? Syntax(attribute), prefix + "Name", problem + hint))
            return nil
        }
        return name
    }
}

// MARK: - OpaqueTypeFinder

/// Finds `some` types, which make a method generic.
private final class OpaqueTypeFinder: SyntaxVisitor {
    private var found = false

    /// Whether `type` contains a `some` type anywhere.
    static func containsOpaqueType(_ type: TypeSyntax) -> Bool {
        let finder = OpaqueTypeFinder(viewMode: .sourceAccurate)
        finder.walk(type)
        return finder.found
    }

    /// Notes a `some` type.
    override func visit(_ node: SomeOrAnyTypeSyntax) -> SyntaxVisitorContinueKind {
        if node.someOrAnySpecifier.tokenKind == .keyword(.some) {
            found = true
        }
        return .visitChildren
    }
}
