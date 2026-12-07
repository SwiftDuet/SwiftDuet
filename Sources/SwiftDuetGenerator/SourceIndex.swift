import SwiftDuetSyntax
import SwiftSyntax

// MARK: - TypeInfo

/// A type declared in the files read, as far as the generator needs to know it.
final class TypeInfo {
    /// What kind of declaration the type is.
    enum Kind {
        case structure
        case classType
        case actor
        case enumeration
        case typeAlias
        case protocolType
    }

    /// The type's name with the names of the types it's nested in, such as `["Outer", "Inner"]`.
    let qualifiedName: [String]
    let kind: Kind
    /// The type's declaration.
    let declaration: DeclSyntax
    /// The file the declaration is in.
    let file: SourceFile
    /// The names of the type's generic parameters.
    let genericParameters: [String]
    /// The types in the declaration's inheritance clause.
    let inheritedTypes: [TypeSyntax]
    /// The type a `typealias` stands for.
    let aliasedType: TypeSyntax?
    /// The member blocks of the declaration and of its extensions, with the file each is in.
    var memberBlocks: [(block: MemberBlockSyntax, file: SourceFile)] = []

    /// Creates the information about a type.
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

    /// The type's name as written in Swift, such as `Outer.Inner`.
    var swiftName: String {
        qualifiedName.joined(separator: ".")
    }

    /// The members of the declaration and of its extensions, with the file each is in.
    var members: [(decl: DeclSyntax, file: SourceFile)] {
        memberBlocks.flatMap { block in block.block.members.map { ($0.decl, block.file) } }
    }
}

// MARK: - ExposedClass

/// A class marked with `@Exposed` in the files read.
struct ExposedClass {
    /// What the class exposes.
    let declaration: ExposedDeclaration
    /// The class's name with the names of the types it's nested in.
    let qualifiedName: [String]
    /// The file the class is in.
    let file: SourceFile
}

// MARK: - SourceIndex

/// Every type and `@Exposed` class declared in the files read.
final class SourceIndex {
    /// The types, by qualified name. A name with more than one declaration is ambiguous.
    private(set) var types: [[String]: [TypeInfo]] = [:]
    /// The `@Exposed` classes, in the order they were found.
    private(set) var exposedClasses: [ExposedClass] = []
    /// The problems found in the `@Exposed` classes and their members.
    private(set) var diagnostics: [GeneratorDiagnostic] = []
    /// The extensions, by the qualified name of the type they extend, until every type is known.
    private var extensions: [[String]: [(MemberBlockSyntax, SourceFile)]] = [:]

    /// Indexes `files`.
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

    /// The type that `name` refers to when written inside `scope`, looking outwards from the innermost type.
    ///
    /// - Returns: The declarations found for the first match; more than one means the name is ambiguous. Empty when
    /// nothing matches.
    func lookup(_ name: [String], in scope: [String]) -> [TypeInfo] {
        for length in stride(from: scope.count, through: 0, by: -1) {
            if let found = types[Array(scope.prefix(length)) + name], !found.isEmpty {
                return found
            }
        }
        return []
    }

    /// Records `decl`, declared inside the types named by `scope`, and the types nested in it.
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

    /// Records the types nested in a member block.
    private func indexMembers(_ block: MemberBlockSyntax, scope: [String], file: SourceFile) {
        for member in block.members {
            index(member.decl, scope: scope, file: file)
        }
    }

    /// Records a type, with its own member block.
    private func register(_ info: TypeInfo, block: MemberBlockSyntax?) {
        if let block {
            info.memberBlocks.append((block: block, file: info.file))
        }
        types[info.qualifiedName, default: []].append(info)
    }

    /// The names of the parameters in a generic parameter clause.
    private func genericParameters(_ clause: GenericParameterClauseSyntax?) -> [String] {
        clause?.parameters.map(\.name.bareName) ?? []
    }

    /// The types in an inheritance clause, still part of the file's syntax tree, so that errors can point at them.
    private func inheritedTypes(_ clause: InheritanceClauseSyntax?) -> [TypeSyntax] {
        clause?.inheritedTypes.map(\.type) ?? []
    }

    /// The components of a type name such as `Outer.Inner`, without generic arguments.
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
