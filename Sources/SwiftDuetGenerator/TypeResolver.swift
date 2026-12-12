import SwiftDuetSyntax
import SwiftParser
import SwiftSyntax

// MARK: - ResolutionError

/// A Swift type that the generated code can't represent.
struct ResolutionError: Error {
    /// The file the error points at.
    let file: SourceFile
    /// The syntax the error points at.
    let node: Syntax
    /// What's wrong.
    let message: String
    /// Whether the error is that a type couldn't be found, as opposed to found but unsupported.
    var isMissingType = false

    /// The error as a diagnostic.
    var diagnostic: GeneratorDiagnostic {
        file.diagnostic(at: node, message)
    }
}

// MARK: - Scope

/// Where a type is written: inside which types, and with which generic parameters in sight.
struct Scope {
    /// The qualified name of the innermost type, such as `["Outer", "Inner"]`, or empty at the top level.
    var path: [String]
    /// The generic parameters that names may refer to.
    var genericParameters: Set<String> = []
}

// MARK: - TypeResolver

/// Turns Swift types into the types of the generated code, and collects the declarations they need.
final class TypeResolver {
    /// Swift modules whose types can be written with the module's name, such as `Foundation.Date`.
    private static let standardModules: Set<String> = ["Swift", "Foundation", "CoreFoundation", "CoreGraphics"]
    /// Standard types that JSON encodes as strings.
    private static let stringTypes: Set<String> = ["String", "Character", "Substring", "Date", "URL", "UUID", "Data"]
    /// Standard integer types, which can also be raw values and dictionary keys.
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
    /// Standard types that JSON encodes as numbers.
    private static let numberTypes = integerTypes.union([
        "Float",
        "Float16",
        "Float32",
        "Float64",
        "Double",
        "CGFloat",
        "Decimal",
    ])
    /// Standard types that JSON encodes as arrays.
    private static let arrayTypes: Set<String> = ["Array", "Set", "ContiguousArray", "ArraySlice"]
    /// Names the generated code uses for its own types, which a generated declaration can't take.
    private static let reservedNames: Set<String> = ["Promise"]

    private let index: SourceIndex
    /// The declarations made so far, by name.
    private(set) var declarations: [String: ScriptDeclaration] = [:]
    /// The Swift type behind each generated name, to find two types that would get the same name.
    private var origins: [String: [String]] = [:]
    /// The types whose declarations are being made, to stop at recursive types.
    private var building: Set<[String]> = []
    /// The type aliases being followed, to stop at aliases that refer to themselves.
    private var following: Set<[String]> = []

    /// Creates a resolver for the types in `index`.
    init(index: SourceIndex) {
        self.index = index
    }

    /// The type of the generated code for the Swift type `type`.
    ///
    /// - Parameters:
    ///   - type: The Swift type.
    ///   - scope: Where the type is written.
    ///   - file: The file the type is in.
    ///   - anchor: The syntax that errors point at, instead of `type`, when `type` isn't part of `file`'s tree.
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

    /// The type of the value `expression`, for a property without a type annotation.
    ///
    /// Literals give their type, and calls to initializers, such as `Model()`, `Model.init()` and `[Item]()`, give the
    /// type they create. Anything else needs a type annotation.
    ///
    /// - Parameters:
    ///   - expression: The property's initial value.
    ///   - scope: Where the property is declared.
    ///   - file: The file the property is in.
    ///   - subject: The property, for the error's message, such as "the @Tell property 'count'".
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
            guard let first = types.first, types.allSatisfy({ $0 == first }) else {
                throw cannotInfer
            }
            return .array(first)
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
            guard let first = types.first, types.allSatisfy({ $0 == first }) else {
                throw cannotInfer
            }
            return .dictionary(first)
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

    /// Parses `text` as a type, or returns `nil` if it isn't one.
    private static func parseType(_ text: String) -> TypeSyntax? {
        let tree = Parser.parse(source: "let _: \(text)")
        guard !tree.hasError, tree.statements.count == 1,
              let variable = tree.statements.first?.item.as(VariableDeclSyntax.self),
              let type = variable.bindings.first?.typeAnnotation?.type else {
            return nil
        }
        return type
    }

    /// The message for a type the generated code can't represent.
    private func unsupported(_ type: String) -> String {
        "the type '\(type)' can't be used from JavaScript; use a Codable structure, an enum with a raw value, or a "
            + "standard type such as String, Int, Bool, Date, an array or a dictionary"
    }

    /// Checks that a dictionary's keys are `String` or `Int`, the only ones that `JSONEncoder` writes as an object's
    /// keys. It writes a dictionary with any other keys, even another integer type such as `Int64`, as an array of keys
    /// and values.
    private func checkKey(_ key: TypeSyntax, file: SourceFile, node: Syntax) throws(ResolutionError) {
        let name = index.typeNameComponents(key)
        let isStandard = name.count == 1 || (name.count == 2 && Self.standardModules.contains(name[0]))
        guard isStandard, let last = name.last, last == "String" || last == "Int" else {
            throw ResolutionError(
                file: file,
                node: node,
                message: "dictionaries used from JavaScript need String or Int keys; JSONEncoder encodes "
                    + "'\(key.trimmedDescription)' keys as an array"
            )
        }
    }

    /// The type named `name`, a type declared in the files read or a standard one.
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

        let isStandard = name.count == 1 || (name.count == 2 && Self.standardModules.contains(name[0]))
        if isStandard, let standard = name.last {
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

    /// The type for a standard Swift type, or `nil` if `name` isn't one the generated code knows.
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

    /// The type for a type declared in the files read.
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

    /// Makes the declaration for `info`, unless it was already made, and returns its name.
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

    /// The union of literals for an enum with a raw value.
    private func enumDeclaration(_ info: TypeInfo, name: String) throws(ResolutionError) -> ScriptDeclaration {
        guard let enumDecl = info.declaration.as(EnumDeclSyntax.self) else {
            throw ResolutionError(file: info.file, node: Syntax(info.declaration), message: unsupported(info.swiftName))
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
        for member in enumDecl.memberBlock.members {
            guard let caseDecl = member.decl.as(EnumCaseDeclSyntax.self) else {
                continue
            }
            for element in caseDecl.elements {
                if element.parameterClause != nil {
                    throw ResolutionError(
                        file: info.file,
                        node: Syntax(element),
                        message: "the case '\(element.name.bareName)' of '\(info.swiftName)' has associated values, "
                            + "which can't be used from JavaScript"
                    )
                }
                let rawValue = element.rawValue?.value
                if isString {
                    if let rawValue {
                        guard let literal = rawValue.as(StringLiteralExprSyntax.self), literal.segments.count == 1,
                              case let .stringSegment(segment) = literal.segments.first else {
                            throw ResolutionError(
                                file: info.file,
                                node: Syntax(rawValue),
                                message: "sd-cli generate can't read this raw value"
                            )
                        }
                        literals.append(ScriptLiteral.string(segment.content.text))
                    }
                    else {
                        literals.append(ScriptLiteral.string(element.name.bareName))
                    }
                }
                else {
                    if let rawValue {
                        guard let value = Self.integer(rawValue) else {
                            throw ResolutionError(
                                file: info.file,
                                node: Syntax(rawValue),
                                message: "sd-cli generate can't read this raw value"
                            )
                        }
                        next = value
                    }
                    literals.append(String(next))
                    next += 1
                }
            }
        }
        return .union(name: name, documentation: Documentation.of(info.declaration), literals: literals)
    }

    /// The value of an integer literal, possibly negative, hexadecimal, octal or binary.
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

    /// The interface for a structure or class, with its stored properties as JSON encodes them.
    private func interfaceDeclaration(_ info: TypeInfo, name: String) throws(ResolutionError) -> ScriptDeclaration {
        var codingKeys: [String: String]?
        for (decl, file) in info.members {
            if let function = decl.as(FunctionDeclSyntax.self), function.name.text == "encode",
               function.signature.parameterClause.parameters.first?.firstName.text == "to" {
                throw customCoding(info, method: "encode(to:)", file: file, node: Syntax(function.name))
            }
            if let initializer = decl.as(InitializerDeclSyntax.self),
               initializer.signature.parameterClause.parameters.first?.firstName.text == "from" {
                throw customCoding(info, method: "init(from:)", file: file, node: Syntax(initializer.initKeyword))
            }
            if let keys = decl.as(EnumDeclSyntax.self), keys.name.text == "CodingKeys" {
                codingKeys = Self.codingKeys(keys)
            }
        }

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

    /// The error for a type with its own coding, whose JSON the generator can't know.
    private func customCoding(_ info: TypeInfo, method: String, file: SourceFile, node: Syntax) -> ResolutionError {
        .init(
            file: file,
            node: node,
            message: "'\(info.swiftName)' has its own \(method), so sd-cli generate can't know its JSON"
        )
    }

    /// The JSON key of each property listed in a `CodingKeys` enum.
    private static func codingKeys(_ keys: EnumDeclSyntax) -> [String: String] {
        var result: [String: String] = [:]
        for member in keys.memberBlock.members {
            guard let caseDecl = member.decl.as(EnumCaseDeclSyntax.self) else {
                continue
            }
            for element in caseDecl.elements {
                let name = element.name.bareName
                if let literal = element.rawValue?.value.as(StringLiteralExprSyntax.self), literal.segments.count == 1,
                   case let .stringSegment(segment) = literal.segments.first {
                    result[name] = segment.content.text
                }
                else {
                    result[name] = name
                }
            }
        }
        return result
    }

    /// Whether a property's accessors are only `willSet` and `didSet`, so it's still stored.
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
