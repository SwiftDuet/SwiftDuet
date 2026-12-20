import SwiftSyntax

/// Parsed syntax representation of an `@Invocable` or `@Ask` parameter.
package struct ParameterDeclaration {
    /// JSON argument key (external label, or internal name if the label is `_`).
    package let key: String
    /// External parameter label as written, or `nil` when `_`.
    package let label: String?
    /// Internal parameter name as written.
    package let internalName: String
    /// Parameter type syntax, preserved for source-accurate diagnostics.
    package let type: TypeSyntax
    /// Parameter syntax node.
    package let syntax: FunctionParameterSyntax

    /// Parameter type as written.
    package var typeText: String {
        type.trimmedDescription
    }
}

// MARK: - MemberRules

/// Validation rules shared by `@Tell`, `@Invocable` and `@Ask` members.
enum MemberRules {
    /// The start of the identifiers of `macro`'s diagnostics: its name in lower camel case, such as `tell`.
    static func idPrefix(of macro: String) -> String {
        macro.prefix(1).lowercased() + macro.dropFirst()
    }

    /// Checks that the member with `attribute` is in the body of an `@Exposed` class, unless `isInExposedClass` is
    /// `nil`, which skips the check.
    ///
    /// - Returns: `false` if it isn't (a diagnostic is appended to `problems`).
    @discardableResult
    static func checkPlace(
        of attribute: AttributeSyntax,
        macro: String,
        isInExposedClass: Bool?,
        problems: inout [SyntaxProblem]
    ) -> Bool {
        guard isInExposedClass == false else {
            return true
        }
        problems.append(SyntaxProblem(
            attribute,
            idPrefix(of: macro) + "OutsideExposed",
            "@\(macro) can only be used in the body of an @Exposed class"
        ))
        return false
    }
}

// MARK: - MethodRules

/// Validation rules shared by `@Invocable` and `@Ask` methods.
enum MethodRules {
    /// Validates that `function` is neither static nor generic and extracts its parameters.
    ///
    /// - Parameters:
    ///   - function: Target method declaration.
    ///   - macro: Macro name (such as `"Invocable"`) used in diagnostic IDs and messages.
    ///   - problems: Diagnostics array populated with any syntax errors.
    /// - Returns: Extracted parameters in declaration order (only valid if no problems were added).
    static func parameters(
        of function: FunctionDeclSyntax,
        macro: String,
        problems: inout [SyntaxProblem]
    ) -> [ParameterDeclaration] {
        let prefix = MemberRules.idPrefix(of: macro)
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

    /// Formats a method signature with its parameter labels, such as `click(direction:)`.
    static func signature(name: String, parameters: [ParameterDeclaration]) -> String {
        name.trimmingBackticks + "(" + parameters.map { ($0.label?.trimmingBackticks ?? "_") + ":" }.joined() + ")"
    }
}

// MARK: - OpaqueTypeFinder

/// Detects `some` opaque parameter or return types that make a method generic.
private final class OpaqueTypeFinder: SyntaxVisitor {
    private var found = false

    /// Returns whether `type` contains any `some` type.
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
