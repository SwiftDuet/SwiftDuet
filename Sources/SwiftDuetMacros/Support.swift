import SwiftDiagnostics
import SwiftDuetSyntax
import SwiftSyntax
import SwiftSyntaxMacros

// MARK: - SwiftDuetDiagnostic

/// A compile-time error reported by one of the SwiftDuet macros.
struct SwiftDuetDiagnostic: DiagnosticMessage {
    let message: String
    let diagnosticID: MessageID
    let severity: DiagnosticSeverity = .error

    /// Creates an error with an identifier in the SwiftDuet domain.
    init(_ id: String, _ message: String) {
        self.message = message
        diagnosticID = MessageID(domain: "SwiftDuet", id: id)
    }
}

extension MacroExpansionContext {
    /// Reports a SwiftDuet error at `node`.
    func error(_ node: some SyntaxProtocol, _ id: String, _ message: String) {
        diagnose(Diagnostic(node: Syntax(node), message: SwiftDuetDiagnostic(id, message)))
    }

    /// Reports each problem as a SwiftDuet error.
    func report(_ problems: [SyntaxProblem]) {
        for problem in problems {
            error(problem.node, problem.id, problem.message)
        }
    }

    /// Whether the declaration being expanded is a member written in the body of an `@Exposed` class.
    ///
    /// The macro's own declaration is skipped when it is the innermost context, as it is for body macros.
    var isInsideExposedClass: Bool {
        var contexts = lexicalContext[...]
        if contexts.first?.is(FunctionDeclSyntax.self) == true {
            contexts = contexts.dropFirst()
        }
        guard let classDecl = contexts.first?.as(ClassDeclSyntax.self) else {
            return false
        }
        return classDecl.attributes.first(named: "Exposed") != nil
    }
}

/// A Swift string literal with the given contents.
func literal(_ text: String) -> String {
    StringLiteralExprSyntax(content: text).description
}
