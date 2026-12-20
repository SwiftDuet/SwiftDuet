import SwiftDuetSyntax
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

/// `@Tell`: turns a stored property into state published to JavaScript.
///
/// The value moves to a private stored property, and the property gets accessors that send each assignment to the page.
public struct TellMacro: AccessorMacro, PeerMacro {
    /// Generates the accessors that store the value privately and send each assignment to the page.
    ///
    /// - Parameters:
    ///   - node: The `@Tell` attribute.
    ///   - declaration: The property the attribute is attached to.
    ///   - context: The context in which to report errors.
    /// - Returns: The `init`, `get` and `set` accessors, or none if the property isn't valid.
    public static func expansion(
        of node: AttributeSyntax,
        providingAccessorsOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AccessorDeclSyntax] {
        let tell = context.reportingProblems { problems in
            TellDeclaration(
                declaration,
                attribute: node,
                isInExposedClass: context.isInsideExposedClass,
                problems: &problems
            )
        }
        guard let tell else {
            return []
        }
        let name = literal(tell.javaScriptName)
        let property = literal(tell.bareProperty)
        let send: CodeBlockItemSyntax = "self.__swiftDuetTell(\(raw: name), property: \(raw: property), newValue)"
        let setter: AccessorDeclSyntax =
            switch tell.emission {
            case .onChange:
                """
                set {
                    let changed = SwiftDuet.__swiftDuetHasChanged(\(raw: tell.storage), newValue)
                    \(raw: tell.storage) = newValue
                    if changed {
                        \(send)
                    }
                }
                """
            case .always:
                """
                set {
                    \(raw: tell.storage) = newValue
                    \(send)
                }
                """
            }
        return [
            """
            @storageRestrictions(initializes: \(raw: tell.storage))
            init(initialValue) {
                \(raw: tell.storage) = initialValue
            }
            """,
            """
            get {
                \(raw: tell.storage)
            }
            """,
            setter,
        ]
    }

    /// Generates the private property that stores the value, named after the property with a `_` prefix.
    ///
    /// - Parameters:
    ///   - node: The `@Tell` attribute.
    ///   - declaration: The property the attribute is attached to.
    ///   - context: The context in which to report errors; this expansion reports none.
    /// - Returns: The storage property, or none if the property isn't valid.
    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        var problems: [SyntaxProblem] = []
        guard let tell = TellDeclaration(declaration, attribute: node, isInExposedClass: nil, problems: &problems) else {
            return []
        }
        let type = tell.binding.typeAnnotation.map(\.trimmedDescription) ?? ""
        let initializer = tell.binding.initializer.map { " " + $0.trimmedDescription } ?? ""
        return ["private var \(raw: tell.storage)\(raw: type)\(raw: initializer)"]
    }
}
