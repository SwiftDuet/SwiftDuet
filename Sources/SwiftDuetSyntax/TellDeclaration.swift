import SwiftSyntax

/// Parsed syntax representation of a `@Tell` property.
package struct TellDeclaration {
    /// Controls when the property emits updates to the page.
    package enum Emission: String {
        case onChange
        case always
    }

    /// The `@Tell` attribute.
    package let attribute: AttributeSyntax
    /// Underlying variable declaration.
    package let variable: VariableDeclSyntax
    /// Property name as written in Swift (preserving backticks if present).
    package let property: String
    /// Unescaped property name.
    package let bareProperty: String
    /// Exposed JavaScript property name.
    package let javaScriptName: String
    /// Update emission mode.
    package let emission: Emission
    /// Pattern binding containing the property's type annotation and initialiser.
    package let binding: PatternBindingSyntax

    /// Name of the synthesised private backing storage property.
    package var storage: String {
        "_" + bareProperty
    }

    /// Parses a `@Tell` property declaration.
    ///
    /// - Parameters:
    ///   - declaration: Declaration annotated with `@Tell`.
    ///   - attribute: The `@Tell` attribute syntax.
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
        guard let variable = declaration.as(VariableDeclSyntax.self),
              variable.bindingSpecifier.tokenKind == .keyword(.var) else {
            problems.append(SyntaxProblem(declaration, "tellNotVar", "@Tell can only be applied to a 'var' property"))
            return nil
        }
        guard variable.bindings.count == 1,
              let binding = variable.bindings.first,
              let pattern = binding.pattern.as(IdentifierPatternSyntax.self) else {
            problems.append(SyntaxProblem(
                variable,
                "tellBindings",
                "@Tell must be applied to a single property, such as 'var count = 0'"
            ))
            return nil
        }
        for keyword in [Keyword.static, .class, .lazy, .weak, .unowned] where variable.modifiers.contains(keyword) {
            problems.append(SyntaxProblem(
                variable,
                "tellModifier",
                "@Tell cannot be applied to a '\(keyword)' property"
            ))
            return nil
        }
        guard binding.accessorBlock == nil else {
            problems.append(SyntaxProblem(
                binding,
                "tellAccessors",
                "@Tell cannot be applied to a property with accessors or observers"
            ))
            return nil
        }
        guard binding.typeAnnotation != nil || binding.initializer != nil else {
            problems.append(SyntaxProblem(binding, "tellType", "@Tell needs a type annotation or an initial value"))
            return nil
        }
        guard isInExposedClass != false else {
            problems.append(SyntaxProblem(
                attribute,
                "tellOutsideExposed",
                "@Tell can only be used in the body of an @Exposed class"
            ))
            return nil
        }

        let nameArgument = StringArgument(attribute, subject: "the JavaScript name", problems: &problems)
        guard nameArgument.isValid else {
            return nil
        }
        let bareProperty = pattern.identifier.bareName
        let javaScriptName = nameArgument.value ?? bareProperty
        if let problem = JavaScriptName.problem(with: javaScriptName) {
            let hint = nameArgument.value == nil ? "; give it another name with @Tell(\"name\")" : ""
            problems.append(SyntaxProblem(nameArgument.node ?? Syntax(attribute), "tellName", problem + hint))
            return nil
        }

        var emission = Emission.onChange
        if let argument = attribute.argument(labelled: "emit") {
            guard let member = argument.expression.as(MemberAccessExprSyntax.self),
                  let value = Emission(rawValue: member.declName.baseName.text) else {
                problems.append(SyntaxProblem(
                    argument.expression,
                    "tellEmit",
                    "'emit:' must be '.onChange' or '.always'"
                ))
                return nil
            }
            emission = value
        }

        self.attribute = attribute
        self.variable = variable
        property = pattern.identifier.trimmed.text
        self.bareProperty = bareProperty
        self.javaScriptName = javaScriptName
        self.emission = emission
        self.binding = binding
    }
}
