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

    /// Runs `read`, which parses a declaration, reports the problems that it adds, and returns its result.
    func reportingProblems<Declaration>(_ read: (inout [SyntaxProblem]) -> Declaration) -> Declaration {
        var problems: [SyntaxProblem] = []
        let declaration = read(&problems)
        report(problems)
        return declaration
    }

    /// Whether the expanding declaration is nested directly inside an `@Exposed` class.
    ///
    /// Skips the innermost context when it is the declaration itself (as happens for body macros).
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

/// Returns a Swift string literal syntax representation of `text`.
func literal(_ text: String) -> String {
    StringLiteralExprSyntax(content: text).description
}
