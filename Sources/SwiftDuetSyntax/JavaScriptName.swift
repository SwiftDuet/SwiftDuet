import SwiftSyntax

/// Validation rules for JavaScript identifier names exposed from Swift declarations.
package enum JavaScriptName {
    /// Words that cannot be used as identifiers in strict-mode JavaScript modules.
    package static let reservedWords: Set<String> = [
        "await",
        "break",
        "case",
        "catch",
        "class",
        "const",
        "continue",
        "debugger",
        "default",
        "delete",
        "do",
        "else",
        "enum",
        "export",
        "extends",
        "false",
        "finally",
        "for",
        "function",
        "if",
        "implements",
        "import",
        "in",
        "instanceof",
        "interface",
        "let",
        "new",
        "null",
        "package",
        "private",
        "protected",
        "public",
        "return",
        "static",
        "super",
        "switch",
        "this",
        "throw",
        "true",
        "try",
        "typeof",
        "var",
        "void",
        "while",
        "with",
        "yield",
    ]

    /// Resolves a member's JavaScript name from the attribute that exposes it, defaulting to its Swift name.
    ///
    /// - Parameters:
    ///   - attribute: The member's attribute, such as `@Tell("name")`.
    ///   - swiftName: The member's unescaped Swift name.
    ///   - macro: The attribute's macro name, such as `"Tell"`, used in diagnostic IDs and messages.
    ///   - problems: Diagnostics array populated if the name isn't a literal or a valid identifier.
    /// - Returns: The resolved name, or `nil` if invalid (a diagnostic is appended to `problems`).
    static func read(
        from attribute: AttributeSyntax,
        default swiftName: String,
        macro: String,
        problems: inout [SyntaxProblem]
    ) -> String? {
        let argument = StringArgument(attribute, subject: "the JavaScript name", problems: &problems)
        guard argument.isValid else {
            return nil
        }
        let name = argument.value ?? swiftName
        if let problem = problem(with: name) {
            let hint = argument.value == nil ? "; give it another name with @\(macro)(\"name\")" : ""
            let id = MemberRules.idPrefix(of: macro) + "Name"
            problems.append(SyntaxProblem(argument.node ?? Syntax(attribute), id, problem + hint))
            return nil
        }
        return name
    }

    /// Returns why `name` is not a valid JavaScript identifier, or `nil` if it is.
    package static func problem(with name: String) -> String? {
        guard !name.isEmpty else {
            return "the JavaScript name cannot be empty"
        }
        guard isIdentifier(name) else {
            return "'\(name)' is not a valid JavaScript identifier"
        }
        guard !reservedWords.contains(name) else {
            return "'\(name)' is a reserved word in JavaScript"
        }
        return nil
    }

    /// Returns whether `name` matches JavaScript identifier syntax (regardless of whether it is a reserved word).
    package static func isIdentifier(_ name: String) -> Bool {
        guard let first = name.first, first.isLetter || first == "_" || first == "$" else {
            return false
        }
        return name.dropFirst().allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
    }
}
