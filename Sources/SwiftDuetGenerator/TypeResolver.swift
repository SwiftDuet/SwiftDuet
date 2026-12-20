import SwiftDuetSyntax
import SwiftParser
import SwiftSyntax

// MARK: - ResolutionError

/// Diagnostic representing a Swift type unsupported in generated bindings.
struct ResolutionError: Error {
    /// Source file containing the error.
    let file: SourceFile
    /// Syntax node anchored to the error.
    let node: Syntax
    /// Human-readable error message.
    let message: String
    /// Whether the failure stems from an unknown/missing type rather than an unsupported construct.
    var isMissingType = false

    /// Converted ``GeneratorDiagnostic``.
    var diagnostic: GeneratorDiagnostic {
        file.diagnostic(at: node, message)
    }
}

// MARK: - Scope

/// Lexical scope surrounding a type reference (enclosing types and visible generic parameters).
struct Scope {
    /// Qualified path of the enclosing type (such as `["Outer", "Inner"]`), or empty at top level.
    var path: [String]
    /// Generic type parameter names in scope.
    var genericParameters: Set<String> = []
}

// MARK: - TypeResolver

/// Resolves Swift types into generated ``ScriptType`` values and collects referenced ``ScriptDeclaration`` definitions.
final class TypeResolver {
    /// Standard Swift/Apple modules whose module-qualified types (e.g. `Foundation.Date`) are recognised.
    private static let standardModules: Set<String> = ["Swift", "Foundation", "CoreFoundation", "CoreGraphics"]
    /// Standard types serialised as JSON strings.
    private static let stringTypes: Set<String> = ["String", "Character", "Substring", "Date", "URL", "UUID", "Data"]
    /// Standard integer types usable as enum raw values and dictionary keys.
    static let integerTypes: Set<String> = [
        "Int",
        "Int8",
        "Int16",
        "Int32",
        "Int64",
        "UInt",
        "UInt8",
        "UInt16",
        "UInt32",
        "UInt64",
    ]
    /// Standard types serialised as JSON numbers.
    private static let numberTypes = integerTypes.union([
        "Float",
        "Float16",
        "Float32",
        "Float64",
        "Double",
        "CGFloat",
        "Decimal",
    ])
    /// Standard collection types serialised as JSON arrays.
    private static let arrayTypes: Set<String> = ["Array", "Set", "ContiguousArray", "ArraySlice"]
    /// Reserved names in generated bindings that user-defined types cannot collide with.
    private static let reservedNames: Set<String> = ["Promise"]

    private let index: SourceIndex
    /// Resolved declarations keyed by generated identifier.
    private(set) var declarations: [String: ScriptDeclaration] = [:]
    /// Qualified Swift type paths mapped from each generated identifier to detect flattening collisions.
    private var origins: [String: [String]] = [:]
    /// Types currently being resolved to guard against recursive references.
    private var building: Set<[String]> = []
    /// Type aliases currently being expanded to detect self-referential cycles.
    private var following: Set<[String]> = []

    /// Creates a type resolver backed by `index`.
    init(index: SourceIndex) {
        self.index = index
    }

    /// Resolves Swift syntax `type` into a ``ScriptType``.
    ///
    /// - Parameters:
    ///   - type: Swift type syntax to resolve.
    ///   - scope: Enclosing lexical scope.
    ///   - file: Source file containing `type`.
    ///   - anchor: Override syntax node for diagnostics when `type` is synthetic or outside `file`.
    func resolve(
        _ type: TypeSyntax,
        in scope: Scope,
        file: SourceFile,
        anchor: Syntax? = nil
    ) throws(ResolutionError) -> ScriptType {
        let node = anchor ?? Syntax(type)
        if let optional = type.as(OptionalTypeSyntax.self) {
            return try .optional(resolve(optional.wrappedType, in: scope, file: file, anchor: anchor))
        }
        if let optional = type.as(ImplicitlyUnwrappedOptionalTypeSyntax.self) {
            return try .optional(resolve(optional.wrappedType, in: scope, file: file, anchor: anchor))
        }
        if let array = type.as(ArrayTypeSyntax.self) {
            return try .array(resolve(array.element, in: scope, file: file, anchor: anchor))
        }
        if let dictionary = type.as(DictionaryTypeSyntax.self) {
            try checkKey(dictionary.key, file: file, node: anchor ?? Syntax(dictionary.key))
            return try .dictionary(resolve(dictionary.value, in: scope, file: file, anchor: anchor))
        }
        if let attributed = type.as(AttributedTypeSyntax.self) {
            return try resolve(attributed.baseType, in: scope, file: file, anchor: anchor)
        }
        if let tuple = type.as(TupleTypeSyntax.self), tuple.elements.count == 1, let only = tuple.elements.first,
           only.firstName == nil {
            return try resolve(only.type, in: scope, file: file, anchor: anchor)
        }
        if let identifier = type.as(IdentifierTypeSyntax.self) {
            let name = identifier.name.bareName
            let arguments = identifier.genericArgumentClause?.arguments
            if arguments == nil, scope.genericParameters.contains(name) {
                return .parameter(name)
            }
            return try resolveNamed([name], arguments: arguments, in: scope, file: file, node: node, anchor: anchor)
        }
        if let member = type.as(MemberTypeSyntax.self) {
            let name = index.typeNameComponents(member.baseType) + [member.name.bareName]
            return try resolveNamed(
                name,
                arguments: member.genericArgumentClause?.arguments,
                in: scope,
                file: file,
                node: node,
                anchor: anchor
            )
        }
        throw ResolutionError(file: file, node: node, message: unsupported(type.trimmedDescription))
    }

    /// Infers the ``ScriptType`` of an initialiser `expression` when a property lacks an explicit type annotation.
    ///
    /// Supports literals and constructor calls such as `Model()`, `Model.init()`, and `[Item]()`; any other expression
    /// requires an explicit type annotation.
    ///
    /// - Parameters:
    ///   - expression: Initialiser expression.
    ///   - scope: Enclosing lexical scope.
    ///   - file: Source file containing the property.
    ///   - subject: Property description used in diagnostics, such as `"the @Tell property 'count'"`.
    func inferType(
        of expression: ExprSyntax,
        in scope: Scope,
        file: SourceFile,
        subject: String
    ) throws(ResolutionError) -> ScriptType {
        let cannotInfer = ResolutionError(
            file: file,
            node: Syntax(expression),
            message: "sd-cli generate can't infer the type of \(subject); give it a type annotation"
        )
        if expression.is(IntegerLiteralExprSyntax.self) || expression.is(FloatLiteralExprSyntax.self) {
            return .number
        }
        if let prefix = expression.as(PrefixOperatorExprSyntax.self), prefix.operator.text == "-",
           prefix.expression.is(IntegerLiteralExprSyntax.self) || prefix.expression.is(FloatLiteralExprSyntax.self) {
            return .number
        }
        if expression.is(StringLiteralExprSyntax.self) {
            return .string
        }
        if expression.is(BooleanLiteralExprSyntax.self) {
            return .boolean
        }
        if let array = expression.as(ArrayExprSyntax.self) {
            var types: [ScriptType] = []
            for element in array.elements {
                try types.append(inferType(of: element.expression, in: scope, file: file, subject: subject))
            }
            guard let element = Self.commonType(of: types) else {
                throw cannotInfer
            }
            return .array(element)
        }
        if let dictionary = expression.as(DictionaryExprSyntax.self),
           case let .elements(elements) = dictionary.content {
            var types: [ScriptType] = []
            for element in elements {
                guard element.key.is(StringLiteralExprSyntax.self) || element.key.is(IntegerLiteralExprSyntax.self) else {
                    throw cannotInfer
                }
                try types.append(inferType(of: element.value, in: scope, file: file, subject: subject))
            }
            guard let value = Self.commonType(of: types) else {
                throw cannotInfer
            }
            return .dictionary(value)
        }
        if let call = expression.as(FunctionCallExprSyntax.self) {
            var callee = call.calledExpression
            if let member = callee.as(MemberAccessExprSyntax.self), member.declName.baseName.text == "init",
               let base = member.base {
                callee = base
            }
            guard let type = Self.parseType(callee.trimmedDescription) else {
                throw cannotInfer
            }
            do {
                return try resolve(type, in: scope, file: file, anchor: Syntax(expression))
            }
            catch where error.isMissingType {
                throw cannotInfer
            }
        }
        throw cannotInfer
    }

    /// Returns the type that all of `types` are, or `nil` if there are none or they differ.
    private static func commonType(of types: [ScriptType]) -> ScriptType? {
        guard let first = types.first, types.allSatisfy({ $0 == first }) else {
            return nil
        }
        return first
    }

    /// Parses `text` as Swift type syntax, returning `nil` if invalid.
    private static func parseType(_ text: String) -> TypeSyntax? {
        let tree = Parser.parse(source: "let _: \(text)")
        guard !tree.hasError, tree.statements.count == 1,
              let variable = tree.statements.first?.item.as(VariableDeclSyntax.self),
              let type = variable.bindings.first?.typeAnnotation?.type else {
            return nil
        }
        return type
    }

    /// Builds an unsupported-type diagnostic message for `type`.
    private func unsupported(_ type: String) -> String {
        "the type '\(type)' can't be used from JavaScript; use a Codable structure, an enum with a raw value or with "
            + "associated values, or a standard type such as String, Int, Bool, Date, an array or a dictionary"
    }

    /// Returns whether `name`, not declared in the sources, can be a standard type's: it has no qualifier, or a
    /// standard
    /// module's.
    private static func canBeStandard(_ name: [String]) -> Bool {
        name.count == 1 || (name.count == 2 && standardModules.contains(name[0]))
    }

    /// Validates that dictionary keys are `String` or `Int` (the only key types `JSONEncoder` serialises as JSON object
    /// keys rather than arrays of alternating keys and values).
    private func checkKey(_ key: TypeSyntax, file: SourceFile, node: Syntax) throws(ResolutionError) {
        let name = index.typeNameComponents(key)
        guard Self.canBeStandard(name), let last = name.last, last == "String" || last == "Int" else {
            throw ResolutionError(
                file: file,
                node: node,
                message: "dictionaries used from JavaScript need String or Int keys; JSONEncoder encodes "
                    + "'\(key.trimmedDescription)' keys as an array"
            )
        }
    }

    /// Resolves a named Swift type (user-declared or standard library/Foundation).
    private func resolveNamed(
        _ name: [String],
        arguments: GenericArgumentListSyntax?,
        in scope: Scope,
        file: SourceFile,
        node: Syntax,
        anchor: Syntax?
    ) throws(ResolutionError) -> ScriptType {
        let written = name.joined(separator: ".")
        var resolvedArguments: [ScriptType] = []
        for argument in arguments ?? [] {
            guard case let .type(type) = argument.argument else {
                throw ResolutionError(file: file, node: node, message: unsupported(written))
            }
            try resolvedArguments.append(resolve(type, in: scope, file: file, anchor: anchor))
        }

        let found = index.lookup(name, in: scope.path)
        if found.count > 1 {
            let files = found.map(\.file.url.lastPathComponent).joined(separator: " and ")
            throw ResolutionError(
                file: file,
                node: node,
                message: "'\(written)' is ambiguous: it's declared in \(files)"
            )
        }
        if let info = found.first {
            return try resolveDeclared(info, arguments: resolvedArguments, written: written, file: file, node: node)
        }

        if Self.canBeStandard(name), let standard = name.last {
            if let type = try resolveStandard(
                standard,
                arguments: resolvedArguments,
                generics: arguments,
                file: file,
                node: node
            ) {
                return type
            }
            if ["Any", "AnyObject", "Void", "Never"].contains(standard) {
                throw ResolutionError(file: file, node: node, message: unsupported(written))
            }
        }
        throw ResolutionError(
            file: file,
            node: node,
            message: "can't find the type '\(written)' in the files read; add the file or directory that declares it",
            isMissingType: true
        )
    }

    /// Resolves a built-in Swift or Foundation type, or returns `nil` if unrecognised.
    private func resolveStandard(
        _ name: String,
        arguments: [ScriptType],
        generics: GenericArgumentListSyntax?,
        file: SourceFile,
        node: Syntax
    ) throws(ResolutionError) -> ScriptType? {
        switch arguments.count {
        case 0 where Self.stringTypes.contains(name):
            return .string
        case 0 where Self.numberTypes.contains(name):
            return .number
        case 0 where name == "Bool":
            return .boolean
        case 1 where name == "Optional":
            return .optional(arguments[0])
        case 1 where Self.arrayTypes.contains(name):
            return .array(arguments[0])
        case 2 where name == "Dictionary":
            if let generics, case let .type(key) = generics.first?.argument {
                try checkKey(key, file: file, node: node)
            }
            return .dictionary(arguments[1])
        default:
            return nil
        }
    }

    /// Resolves a type declared in the indexed Swift sources.
    private func resolveDeclared(
        _ info: TypeInfo,
        arguments: [ScriptType],
        written: String,
        file: SourceFile,
        node: Syntax
    ) throws(ResolutionError) -> ScriptType {
        switch info.kind {
        case .typeAlias:
            guard info.genericParameters.isEmpty, arguments.isEmpty, let aliased = info.aliasedType else {
                throw ResolutionError(
                    file: file,
                    node: node,
                    message: "sd-cli generate doesn't support generic type aliases such as '\(written)'"
                )
            }
            guard following.insert(info.qualifiedName).inserted else {
                throw ResolutionError(file: file, node: node, message: "the type alias '\(written)' refers to itself")
            }
            defer { following.remove(info.qualifiedName) }
            return try resolve(aliased, in: Scope(path: Array(info.qualifiedName.dropLast())), file: info.file)
        case .protocolType:
            throw ResolutionError(
                file: file,
                node: node,
                message: "'\(written)' is a protocol; the generated code needs a concrete type"
            )
        case .enumeration, .structure, .classType, .actor:
            guard arguments.count == info.genericParameters.count else {
                throw ResolutionError(
                    file: file,
                    node: node,
                    message: "'\(written)' needs \(info.genericParameters.count) generic arguments"
                )
            }
            let name = try declare(info, file: file, node: node)
            return .reference(name, arguments)
        }
    }

    /// Generates and caches a declaration for `info` if needed and returns its generated identifier.
    private func declare(_ info: TypeInfo, file: SourceFile, node: Syntax) throws(ResolutionError) -> String {
        let name = info.qualifiedName.joined()
        if let origin = origins[name], origin != info.qualifiedName {
            throw ResolutionError(
                file: file,
                node: node,
                message: "the types '\(origin.joined(separator: "."))' and '\(info.swiftName)' would both be called "
                    + "'\(name)' in the generated code; rename one of them"
            )
        }
        if Self.reservedNames.contains(name) {
            throw ResolutionError(
                file: file,
                node: node,
                message: "the type '\(info.swiftName)' would hide the generated code's '\(name)'; rename it"
            )
        }
        origins[name] = info.qualifiedName
        guard declarations[name] == nil, building.insert(info.qualifiedName).inserted else {
            return name
        }
        defer { building.remove(info.qualifiedName) }
        if info.kind == .enumeration {
            declarations[name] = try enumDeclaration(info, name: name)
        }
        else {
            declarations[name] = try interfaceDeclaration(info, name: name)
        }
        return name
    }

    /// Builds the declaration of an enum: the union of its raw values (`String`, `Character` or integer), or, when a
    /// case has associated values, the union of the objects that its synthesized `Codable` conformance writes.
    private func enumDeclaration(_ info: TypeInfo, name: String) throws(ResolutionError) -> ScriptDeclaration {
        guard let enumDecl = info.declaration.as(EnumDeclSyntax.self) else {
            throw ResolutionError(file: info.file, node: Syntax(info.declaration), message: unsupported(info.swiftName))
        }
        let cases = enumDecl.memberBlock.members.compactMap { $0.decl.as(EnumCaseDeclSyntax.self) }
        if cases.contains(where: { $0.elements.contains { $0.parameterClause != nil } }) {
            return try caseUnionDeclaration(info, name: name, cases: cases)
        }
        let rawType = info.inheritedTypes.first.map { index.typeNameComponents($0).last ?? "" } ?? ""
        let isString = rawType == "String" || rawType == "Character"
        guard isString || Self.integerTypes.contains(rawType) else {
            throw ResolutionError(
                file: info.file,
                node: Syntax(enumDecl.name),
                message: "the enum '\(info.swiftName)' needs a String or integer raw value to be used from JavaScript"
            )
        }
        var literals: [String] = []
        var next = 0
        for caseDecl in cases {
            for element in caseDecl.elements {
                if isString {
                    let value = try rawValue(of: element, in: info.file, as: \.plainStringLiteral)
                    literals.append(ScriptLiteral.string(value ?? element.name.bareName))
                }
                else {
                    next = try rawValue(of: element, in: info.file, as: Self.integer) ?? next
                    literals.append(String(next))
                    next += 1
                }
            }
        }
        return .union(name: name, documentation: Documentation.of(info.declaration), literals: literals)
    }

    /// Builds the union of the objects that the synthesized `Codable` conformance of an enum with associated values
    /// writes: one per case, whose only key is the case's, holding the case's associated values under their labels, or
    /// `_0`, `_1`… by their position when they have none.
    ///
    /// As in Swift, the enum's `CodingKeys` renames the cases, and those it leaves out can't be encoded, so the union
    /// leaves them out too; a case's own coding keys, such as `LoadedCodingKeys` for `loaded`, rename its associated
    /// values, and those that they leave out aren't encoded.
    private func caseUnionDeclaration(
        _ info: TypeInfo,
        name: String,
        cases: [EnumCaseDeclSyntax]
    ) throws(ResolutionError) -> ScriptDeclaration {
        let keyEnums = try codingKeyEnums(of: info)
        let caseKeys = keyEnums["CodingKeys"].map(Self.codingKeys)
        let scope = Scope(path: info.qualifiedName, genericParameters: Set(info.genericParameters))
        var scriptCases: [ScriptCase] = []
        for caseDecl in cases {
            for element in caseDecl.elements {
                let caseName = element.name.bareName
                if let caseKeys, caseKeys[caseName] == nil {
                    continue
                }
                let valueKeys = keyEnums[Self.codingKeysName(ofCase: caseName)].map(Self.codingKeys)
                var fields: [ScriptField] = []
                for (position, parameter) in (element.parameterClause?.parameters ?? []).enumerated() {
                    let label = parameter.firstName.map(\.bareName).flatMap { $0 == "_" ? nil : $0 } ?? "_\(position)"
                    if let valueKeys, valueKeys[label] == nil {
                        continue
                    }
                    let type = try resolve(parameter.type, in: scope, file: info.file).unwrapped
                    fields.append(ScriptField(
                        key: valueKeys?[label] ?? label,
                        type: type.type,
                        isOptional: type.isOptional,
                        documentation: nil
                    ))
                }
                scriptCases.append(ScriptCase(
                    key: caseKeys?[caseName] ?? caseName,
                    fields: fields,
                    documentation: Documentation.of(caseDecl)
                ))
            }
        }
        return .caseUnion(
            name: name,
            documentation: Documentation.of(info.declaration),
            parameters: info.genericParameters,
            cases: scriptCases
        )
    }

    /// The name of the enum that chooses and renames the associated values of the case `caseName`, as Swift's
    /// synthesized `Codable` conformance looks for it: the case's name, with its first letter in upper case if it's a
    /// lower-case ASCII letter, followed by `CodingKeys`.
    private static func codingKeysName(ofCase caseName: String) -> String {
        guard let first = caseName.first, first.isASCII, first.isLowercase else {
            return caseName + "CodingKeys"
        }
        return first.uppercased() + caseName.dropFirst() + "CodingKeys"
    }

    /// Returns what `read` makes of the raw value given to an enum's case, or `nil` if it gives none.
    private func rawValue<Value>(
        of element: EnumCaseElementSyntax,
        in file: SourceFile,
        as read: (ExprSyntax) -> Value?
    ) throws(ResolutionError) -> Value? {
        guard let expression = element.rawValue?.value else {
            return nil
        }
        guard let value = read(expression) else {
            throw ResolutionError(
                file: file,
                node: Syntax(expression),
                message: "sd-cli generate can't read this raw value"
            )
        }
        return value
    }

    /// Evaluates an integer literal expression (including negative, hex, octal, and binary literals).
    private static func integer(_ expression: ExprSyntax) -> Int? {
        var sign = 1
        var expression = expression
        if let prefix = expression.as(PrefixOperatorExprSyntax.self), prefix.operator.text == "-" {
            sign = -1
            expression = prefix.expression
        }
        guard let literal = expression.as(IntegerLiteralExprSyntax.self) else {
            return nil
        }
        let text = literal.literal.text.replacingOccurrences(of: "_", with: "")
        let value: Int? =
            switch text.prefix(2) {
            case "0x": Int(text.dropFirst(2), radix: 16)
            case "0o": Int(text.dropFirst(2), radix: 8)
            case "0b": Int(text.dropFirst(2), radix: 2)
            default: Int(text)
            }
        return value.map { $0 * sign }
    }

    /// Builds an interface declaration from a struct or class's stored `Codable` properties.
    private func interfaceDeclaration(_ info: TypeInfo, name: String) throws(ResolutionError) -> ScriptDeclaration {
        let codingKeys = try codingKeyEnums(of: info)["CodingKeys"].map(Self.codingKeys)
        let scope = Scope(path: info.qualifiedName, genericParameters: Set(info.genericParameters))
        var fields: [ScriptField] = []
        for member in info.memberBlocks.first?.block.members ?? [] {
            guard let variable = member.decl.as(VariableDeclSyntax.self),
                  !variable.modifiers.contains(.static), !variable.modifiers.contains(.class) else {
                continue
            }
            var annotation: TypeSyntax?
            var variableFields: [ScriptField] = []
            for binding in variable.bindings.reversed() {
                if let type = binding.typeAnnotation?.type {
                    annotation = type
                }
                if let accessors = binding.accessorBlock, !Self.hasOnlyObservers(accessors) {
                    continue
                }
                guard let pattern = binding.pattern.as(IdentifierPatternSyntax.self) else {
                    throw ResolutionError(
                        file: info.file,
                        node: Syntax(binding.pattern),
                        message: unsupported(info.swiftName)
                    )
                }
                if variable.modifiers.contains(.lazy) {
                    throw ResolutionError(
                        file: info.file,
                        node: Syntax(variable),
                        message: "'lazy' properties of types used from JavaScript aren't supported"
                    )
                }
                let property = pattern.identifier.bareName
                if let codingKeys, codingKeys[property] == nil {
                    continue
                }
                let type: ScriptType
                if let annotation {
                    type = try resolve(annotation, in: scope, file: info.file)
                }
                else if let initializer = binding.initializer?.value {
                    type = try inferType(
                        of: initializer,
                        in: scope,
                        file: info.file,
                        subject: "the property '\(property)' of '\(info.swiftName)'"
                    )
                }
                else {
                    throw ResolutionError(
                        file: info.file,
                        node: Syntax(binding),
                        message: "the property '\(property)' of '\(info.swiftName)' needs a type annotation"
                    )
                }
                let unwrapped = type.unwrapped
                variableFields.append(ScriptField(
                    key: codingKeys?[property] ?? property,
                    type: unwrapped.type,
                    isOptional: unwrapped.isOptional,
                    documentation: Documentation.of(variable)
                ))
            }
            fields += variableFields.reversed()
        }
        return .interface(
            name: name,
            documentation: Documentation.of(info.declaration),
            parameters: info.genericParameters,
            fields: fields
        )
    }

    /// Returns the enums nested in `info`, in its declaration or its extensions, whose names end in `CodingKeys`, by
    /// name, after checking that `info` has neither its own `encode(to:)` nor its own `init(from:)`.
    private func codingKeyEnums(of info: TypeInfo) throws(ResolutionError) -> [String: EnumDeclSyntax] {
        var keyEnums: [String: EnumDeclSyntax] = [:]
        for (decl, file) in info.members {
            if let function = decl.as(FunctionDeclSyntax.self), function.name.text == "encode",
               function.signature.parameterClause.parameters.first?.firstName.text == "to" {
                throw customCoding(info, method: "encode(to:)", file: file, node: Syntax(function.name))
            }
            if let initializer = decl.as(InitializerDeclSyntax.self),
               initializer.signature.parameterClause.parameters.first?.firstName.text == "from" {
                throw customCoding(info, method: "init(from:)", file: file, node: Syntax(initializer.initKeyword))
            }
            if let keys = decl.as(EnumDeclSyntax.self), keys.name.text.hasSuffix("CodingKeys") {
                keyEnums[keys.name.text] = keys
            }
        }
        return keyEnums
    }

    /// Builds a diagnostic for types with custom `Codable` conformance whose JSON structure cannot be statically
    /// inferred.
    private func customCoding(_ info: TypeInfo, method: String, file: SourceFile, node: Syntax) -> ResolutionError {
        .init(
            file: file,
            node: node,
            message: "'\(info.swiftName)' has its own \(method), so sd-cli generate can't know its JSON"
        )
    }

    /// Maps Swift property names to JSON keys from a nested `CodingKeys` enum.
    private static func codingKeys(_ keys: EnumDeclSyntax) -> [String: String] {
        var result: [String: String] = [:]
        for member in keys.memberBlock.members {
            guard let caseDecl = member.decl.as(EnumCaseDeclSyntax.self) else {
                continue
            }
            for element in caseDecl.elements {
                let name = element.name.bareName
                result[name] = element.rawValue?.value.plainStringLiteral ?? name
            }
        }
        return result
    }

    /// Returns whether an accessor block contains only property observers (`willSet`/`didSet`), keeping it a stored
    /// property.
    private static func hasOnlyObservers(_ block: AccessorBlockSyntax) -> Bool {
        switch block.accessors {
        case let .accessors(accessors):
            accessors.allSatisfy { accessor in
                accessor.accessorSpecifier.tokenKind == .keyword(.willSet)
                    || accessor.accessorSpecifier.tokenKind == .keyword(.didSet)
            }
        default:
            false
        }
    }
}
