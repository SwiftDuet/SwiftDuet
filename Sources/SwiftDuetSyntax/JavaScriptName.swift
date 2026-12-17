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
