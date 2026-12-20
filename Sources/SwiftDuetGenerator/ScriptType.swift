import Foundation
import SwiftDuetSyntax

// MARK: - ScriptType

/// TypeScript/JSDoc type representation used in generated bindings.
indirect enum ScriptType: Hashable {
    case string
    case number
    case boolean
    /// Nullable type (`T | null`), corresponding to Swift `Optional`.
    case optional(ScriptType)
    /// Read-only array (`readonly T[]`).
    case array(ScriptType)
    /// Read-only string-keyed dictionary (`{ readonly [key: string]: T }`).
    case dictionary(ScriptType)
    /// Reference to a generated type declaration with optional generic arguments.
    case reference(String, [ScriptType])
    /// Generic type parameter of the enclosing declaration.
    case parameter(String)

    /// TypeScript type spelling, such as `readonly (number | null)[]`.
    var rendered: String {
        switch self {
        case .string: "string"
        case .number: "number"
        case .boolean: "boolean"
        case let .optional(wrapped):
            switch wrapped {
            case .optional:
                wrapped.rendered
            default:
                wrapped.rendered + " | null"
            }
        case let .array(element):
            "readonly " + element.renderedAsOperand + "[]"
        case let .dictionary(value):
            "{ readonly [key: string]: \(value.rendered) }"
        case let .reference(name, arguments):
            arguments.isEmpty ? name : name + "<" + arguments.map(\.rendered).joined(separator: ", ") + ">"
        case let .parameter(name):
            name
        }
    }

    /// TypeScript type spelling parenthesised when needed inside higher-precedence operators such as `[]`.
    var renderedAsOperand: String {
        switch self {
        case .optional, .array: "(" + rendered + ")"
        default: rendered
        }
    }

    /// TypeScript union with `undefined` for optional properties or arguments.
    var renderedOrUndefined: String {
        rendered + " | undefined"
    }

    /// Names of all generated declarations referenced by this type, in traversal order.
    var references: [String] {
        switch self {
        case .string, .number, .boolean, .parameter:
            []
        case let .optional(wrapped), let .array(wrapped), let .dictionary(wrapped):
            wrapped.references
        case let .reference(name, arguments):
            [name] + arguments.flatMap(\.references)
        }
    }

    /// Unwraps a single outer `optional` layer and indicates whether one was present.
    var unwrapped: (type: ScriptType, isOptional: Bool) {
        switch self {
        case let .optional(wrapped):
            (wrapped, true)
        default:
            (self, false)
        }
    }
}

// MARK: - ScriptDeclaration

/// A property on a generated interface or object type.
struct ScriptField {
    /// JSON property key.
    let key: String
    /// Property value type (with any outer optionality extracted into `isOptional`).
    let type: ScriptType
    /// Whether the property may be omitted when `nil` in Swift JSON encoding.
    let isOptional: Bool
    /// Extracted doc comment.
    let documentation: String?
}

/// A case of an enum with associated values, which `JSONEncoder` writes as an object whose only key is the case's.
struct ScriptCase {
    /// JSON key of the case.
    let key: String
    /// The associated values that are encoded, which are the properties of the object under the case's key.
    let fields: [ScriptField]
    /// Extracted doc comment.
    let documentation: String?
}

/// Type declaration emitted into generated bindings from a Swift type.
enum ScriptDeclaration {
    /// String- or integer-literal union derived from a `RawRepresentable` enum.
    case union(name: String, documentation: String?, literals: [String])
    /// Union of single-key objects derived from an enum with associated values, as its synthesized `Codable`
    /// conformance writes it.
    case caseUnion(name: String, documentation: String?, parameters: [String], cases: [ScriptCase])
    /// Interface derived from a `Codable` struct or class.
    case interface(name: String, documentation: String?, parameters: [String], fields: [ScriptField])

    /// Declaration name.
    var name: String {
        switch self {
        case let .union(name, _, _), let .caseUnion(name, _, _, _), let .interface(name, _, _, _): name
        }
    }

    /// Names of other generated declarations referenced by this declaration, in order.
    var references: [String] {
        switch self {
        case .union: []
        case let .caseUnion(_, _, _, cases): cases.flatMap { $0.fields.flatMap(\.type.references) }
        case let .interface(_, _, _, fields): fields.flatMap(\.type.references)
        }
    }
}

// MARK: - Script literals

/// JavaScript literal and object key formatting helpers.
enum ScriptLiteral {
    /// Formats `text` as a JSON-escaped JavaScript string literal (such as `"up"`).
    static func string(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode(text), let literal = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return literal
    }

    /// Returns `name` unquoted if it is a valid identifier, or quoted as a string literal otherwise.
    static func key(_ name: String) -> String {
        JavaScriptName.isIdentifier(name) ? name : string(name)
    }
}
