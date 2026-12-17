import SwiftDuetSyntax
import SwiftSyntax

// MARK: - TypeInfo

/// Metadata for a Swift type declared across parsed source files.
final class TypeInfo {
    /// Swift declaration kind.
    enum Kind {
        case structure
        case classType
        case actor
        case enumeration
        case typeAlias
        case protocolType
    }

    /// Qualified type path components, such as `["Outer", "Inner"]`.
    let qualifiedName: [String]
    let kind: Kind
    /// Primary syntax declaration node.
    let declaration: DeclSyntax
    /// Source file containing the primary declaration.
    let file: SourceFile
    /// Declared generic parameter names.
    let genericParameters: [String]
    /// Inherited type syntax nodes from the inheritance clause.
    let inheritedTypes: [TypeSyntax]
    /// Underlying type for `typealias` declarations.
    let aliasedType: TypeSyntax?
    /// Primary and extension member blocks paired with their declaring source files.
    var memberBlocks: [(block: MemberBlockSyntax, file: SourceFile)] = []

    /// Creates type metadata.
    init(
        qualifiedName: [String],
        kind: Kind,
        declaration: DeclSyntax,
        file: SourceFile,
        genericParameters: [String],
        inheritedTypes: [TypeSyntax],
        aliasedType: TypeSyntax? = nil
    ) {
        self.qualifiedName = qualifiedName
        self.kind = kind
        self.declaration = declaration
        self.file = file
        self.genericParameters = genericParameters
        self.inheritedTypes = inheritedTypes
        self.aliasedType = aliasedType
    }

    /// Swift dot-separated type name, such as `Outer.Inner`.
    var swiftName: String {
        qualifiedName.joined(separator: ".")
    }

    /// All member declarations across the primary declaration and its extensions, paired with their declaring files.
    var members: [(decl: DeclSyntax, file: SourceFile)] {
        memberBlocks.flatMap { block in block.block.members.map { ($0.decl, block.file) } }
    }
}

// MARK: - ExposedClass

/// Parsed `@Exposed` class and its source context.
struct ExposedClass {
    /// Parsed exposed declaration and members.
    let declaration: ExposedDeclaration
    /// Qualified type name components including enclosing types.
    let qualifiedName: [String]
    /// Source file declaring the class.
    let file: SourceFile
}

// MARK: - SourceIndex

/// Index of all types and `@Exposed` classes across parsed source files.
final class SourceIndex {
    /// Indexed types keyed by qualified name (multiple entries indicate ambiguity).
    private(set) var types: [[String]: [TypeInfo]] = [:]
    /// Discovered `@Exposed` classes in encounter order.
    private(set) var exposedClasses: [ExposedClass] = []
    /// Syntax diagnostics collected from `@Exposed` classes and their members.
    private(set) var diagnostics: [GeneratorDiagnostic] = []
    /// Extension member blocks staged until all primary type declarations are indexed.
    private var extensions: [[String]: [(MemberBlockSyntax, SourceFile)]] = [:]

    /// Builds a type index from `files`.
    init(files: [SourceFile]) {
        for file in files {
            for item in file.tree.statements {
                if case let .decl(decl) = item.item {
                    index(decl, scope: [], file: file)
                }
            }
        }
        for (name, blocks) in extensions {
            for info in types[name] ?? [] {
                info.memberBlocks += blocks.map { (block: $0.0, file: $0.1) }
            }
        }
        extensions = [:]
    }

    /// Resolves `name` starting from `scope` and walking outward to enclosing scopes.
    ///
    /// - Returns: Matching type declarations at the innermost matching scope (empty if unresolved; more than one
    /// indicates ambiguity).
    func lookup(_ name: [String], in scope: [String]) -> [TypeInfo] {
        for length in stride(from: scope.count, through: 0, by: -1) {
            if let found = types[Array(scope.prefix(length)) + name], !found.isEmpty {
                return found
            }
        }
        return []
    }

    /// Indexes `decl` within enclosing `scope` along with any nested declarations.
    private func index(_ decl: DeclSyntax, scope: [String], file: SourceFile) {
        if let classDecl = decl.as(ClassDeclSyntax.self) {
            let name = scope + [classDecl.name.bareName]
            register(TypeInfo(
                qualifiedName: name,
                kind: .classType,
                declaration: decl,
                file: file,
                genericParameters: genericParameters(classDecl.genericParameterClause),
                inheritedTypes: inheritedTypes(classDecl.inheritanceClause)
            ), block: classDecl.memberBlock)
            if let attribute = classDecl.attributes.first(named: "Exposed") {
                var problems: [SyntaxProblem] = []
                if let exposed = ExposedDeclaration(
                    classDecl,
                    attribute: attribute,
                    includesMemberProblems: true,
                    problems: &problems
                ) {
                    exposedClasses.append(ExposedClass(declaration: exposed, qualifiedName: name, file: file))
                }
                diagnostics += problems.map { file.diagnostic(at: $0.node, $0.message) }
            }
            indexMembers(classDecl.memberBlock, scope: name, file: file)
        }
        else if let structDecl = decl.as(StructDeclSyntax.self) {
            let name = scope + [structDecl.name.bareName]
            register(TypeInfo(
                qualifiedName: name,
                kind: .structure,
                declaration: decl,
                file: file,
                genericParameters: genericParameters(structDecl.genericParameterClause),
                inheritedTypes: inheritedTypes(structDecl.inheritanceClause)
            ), block: structDecl.memberBlock)
            indexMembers(structDecl.memberBlock, scope: name, file: file)
        }
        else if let enumDecl = decl.as(EnumDeclSyntax.self) {
            let name = scope + [enumDecl.name.bareName]
            register(TypeInfo(
                qualifiedName: name,
                kind: .enumeration,
                declaration: decl,
                file: file,
                genericParameters: genericParameters(enumDecl.genericParameterClause),
                inheritedTypes: inheritedTypes(enumDecl.inheritanceClause)
            ), block: enumDecl.memberBlock)
            indexMembers(enumDecl.memberBlock, scope: name, file: file)
        }
        else if let actorDecl = decl.as(ActorDeclSyntax.self) {
            let name = scope + [actorDecl.name.bareName]
            register(TypeInfo(
                qualifiedName: name,
                kind: .actor,
                declaration: decl,
                file: file,
                genericParameters: genericParameters(actorDecl.genericParameterClause),
                inheritedTypes: inheritedTypes(actorDecl.inheritanceClause)
            ), block: actorDecl.memberBlock)
            indexMembers(actorDecl.memberBlock, scope: name, file: file)
        }
        else if let protocolDecl = decl.as(ProtocolDeclSyntax.self) {
            register(TypeInfo(
                qualifiedName: scope + [protocolDecl.name.bareName],
                kind: .protocolType,
                declaration: decl,
                file: file,
                genericParameters: [],
                inheritedTypes: inheritedTypes(protocolDecl.inheritanceClause)
            ), block: nil)
        }
        else if let alias = decl.as(TypeAliasDeclSyntax.self) {
            register(TypeInfo(
                qualifiedName: scope + [alias.name.bareName],
                kind: .typeAlias,
                declaration: decl,
                file: file,
                genericParameters: genericParameters(alias.genericParameterClause),
                inheritedTypes: [],
                aliasedType: alias.initializer.value
            ), block: nil)
        }
        else if let extensionDecl = decl.as(ExtensionDeclSyntax.self) {
            let name = typeNameComponents(extensionDecl.extendedType)
            extensions[name, default: []].append((extensionDecl.memberBlock, file))
            indexMembers(extensionDecl.memberBlock, scope: name, file: file)
        }
        else if let ifConfig = decl.as(IfConfigDeclSyntax.self) {
            for clause in ifConfig.clauses {
                if case let .decls(members) = clause.elements {
                    for member in members {
                        index(member.decl, scope: scope, file: file)
                    }
                }
            }
        }
    }

    /// Indexes all declarations nested inside a member block.
    private func indexMembers(_ block: MemberBlockSyntax, scope: [String], file: SourceFile) {
        for member in block.members {
            index(member.decl, scope: scope, file: file)
        }
    }

    /// Registers a type declaration and attaches its primary member block.
    private func register(_ info: TypeInfo, block: MemberBlockSyntax?) {
        if let block {
            info.memberBlocks.append((block: block, file: info.file))
        }
        types[info.qualifiedName, default: []].append(info)
    }

    /// Extracts generic parameter names from a generic parameter clause.
    private func genericParameters(_ clause: GenericParameterClauseSyntax?) -> [String] {
        clause?.parameters.map(\.name.bareName) ?? []
    }

    /// Extracts inherited type syntax nodes preserved for accurate diagnostics.
    private func inheritedTypes(_ clause: InheritanceClauseSyntax?) -> [TypeSyntax] {
        clause?.inheritedTypes.map(\.type) ?? []
    }

    /// Splits a type syntax such as `Outer.Inner` into name components, stripping generic arguments.
    func typeNameComponents(_ type: TypeSyntax) -> [String] {
        if let identifier = type.as(IdentifierTypeSyntax.self) {
            return [identifier.name.bareName]
        }
        if let member = type.as(MemberTypeSyntax.self) {
            return typeNameComponents(member.baseType) + [member.name.bareName]
        }
        return [type.trimmedDescription]
    }
}
