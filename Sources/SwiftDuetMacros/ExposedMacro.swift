import SwiftDuetSyntax
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

/// `@Exposed`: generates the table of state, methods and questions that a window exposes to JavaScript.
///
/// The table is built by an override of `Window.__swiftDuetRegister(_:)`, which first calls the superclass's, so that
/// tables chain through inheritance. Each `@Invocable` method also gets a `Decodable` structure for its arguments. The
/// path given to the macro is only read by `sd-cli generate`.
public struct ExposedMacro: MemberMacro {
    /// Generates the arguments structures and the `__swiftDuetRegister(_:)` override of an exposed class.
    ///
    /// - Parameters:
    ///   - node: The `@Exposed` attribute.
    ///   - declaration: The class the attribute is attached to.
    ///   - protocols: The protocols the compiler asks to conform to; unused.
    ///   - context: The context in which to report errors.
    /// - Returns: The new members, or none if the class can't be exposed.
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        let exposed = context.reportingProblems { problems in
            ExposedDeclaration(
                declaration,
                attribute: node,
                includesMemberProblems: false,
                problems: &problems
            )
        }
        guard let exposed else {
            return []
        }

        let className = exposed.classDecl.name.trimmed.text
        var registrations: [String] = []
        for tell in exposed.tells {
            registrations.append(
                "registry.tell(\(literal(tell.javaScriptName)), property: \(literal(tell.bareProperty)), "
                    + "of: \(className).self) { $0.\(tell.property) }"
            )
        }

        var argumentTypes: [String] = []
        for (index, invocable) in exposed.invocables.enumerated() {
            let typeName = "__SwiftDuetArguments.A\(index)"
            let properties = invocable.parameters.map { "let `\($0.key)`: \($0.typeText)" }
            argumentTypes.append(
                "nonisolated struct A\(index): Decodable {\n" + properties.map { "    " + $0 + "\n" }.joined() + "}"
            )

            let arguments = invocable.parameters.map { parameter in
                (parameter.label.map { $0 + ": " } ?? "") + "arguments.`\(parameter.key)`"
            }
            let call = (invocable.isThrowing ? "try " : "")
                + "target.\(invocable.name)(\(arguments.joined(separator: ", ")))"
            let body = invocable.returnsValue ? "return \(call)" : "\(call)\nreturn SwiftDuet.__SwiftDuetNull()"
            let keys = "[" + invocable.parameters.map { literal($0.key) }.joined(separator: ", ") + "]"
            registrations.append(
                """
                registry.invocable(\(literal(invocable.javaScriptName)), method: \(literal(invocable.signature)), \
                of: \(className).self, keys: \(keys), arguments: \(typeName).self) { \
                (target: \(className), arguments: \(typeName)) throws -> any Encodable in
                \(body)
                }
                """
            )
        }

        for ask in exposed.asks {
            registrations.append(
                "registry.question(\(literal(ask.javaScriptName)), method: \(literal(ask.signature)), "
                    + "of: \(className).self)"
            )
        }

        var members: [DeclSyntax] = []
        if !argumentTypes.isEmpty {
            members.append(
                """
                private enum __SwiftDuetArguments {
                \(raw: argumentTypes.joined(separator: "\n"))
                }
                """
            )
        }
        let body = (["super.__swiftDuetRegister(&registry)"] + registrations).joined(separator: "\n")
        members.append(
            """
            \(
                raw: accessModifier(of: exposed.classDecl)
            )override class func __swiftDuetRegister(_ registry: inout SwiftDuet.__SwiftDuetRegistry) {
            \(raw: body)
            }
            """
        )
        return members
    }

    /// The access modifier the generated override needs, so that it is as visible as the class.
    private static func accessModifier(of classDecl: ClassDeclSyntax) -> String {
        for modifier in classDecl.modifiers {
            switch modifier.name.tokenKind {
            case .keyword(.open): return "open "
            case .keyword(.public): return "public "
            case .keyword(.package): return "package "
            default: continue
            }
        }
        return ""
    }
}
