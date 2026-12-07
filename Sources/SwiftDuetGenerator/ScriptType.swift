import Foundation
import SwiftDuetSyntax

// MARK: - ScriptType

/// A type as the generated code writes it, in TypeScript's notation (which JSDoc uses too).
indirect enum ScriptType: Hashable {
    case string
    case number
    case boolean
    /// The type or `null`, such as a Swift `Optional`.
    case optional(ScriptType)
    /// A read-only array.
    case array(ScriptType)
    /// A read-only object with string keys.
    case dictionary(ScriptType)
    /// A generated declaration, by name, with its generic arguments.
    case reference(String, [ScriptType])
    /// A generic parameter of the declaration being written.
    case parameter(String)

    /// The type in TypeScript's notation, such as `readonly (number | null)[]`.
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

    /// The type in TypeScript's notation, in parentheses where an operator such as `[]` needs them.
    var renderedAsOperand: String {
        switch self {
        case .optional, .array: "(" + rendered + ")"
        default: rendered
        }
    }

    /// The type with `undefined` added, for a value that may be left out.
    var renderedOrUndefined: String {
        rendered + " | undefined"
    }

    /// The names of the generated declarations this type refers to, in order.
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

    /// The type without its outermost `Optional`, and whether there was one.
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

/// A property of a generated interface.
struct ScriptField {
    /// The property's key in JSON.
    let key: String
    /// The property's type, without the `Optional` that `isOptional` stands for.
    let type: ScriptType
    /// Whether the property may be left out, which is how JSON encodes a `nil` property.
    let isOptional: Bool
    /// The property's documentation.
    let documentation: String?
}

/// A type declared by the generated code, made from a Swift type.
enum ScriptDeclaration {
    /// A union of literals, made from an enum with a raw value.
    case union(name: String, documentation: String?, literals: [String])
    /// An interface, made from a `Codable` structure or class.
    case interface(name: String, documentation: String?, parameters: [String], fields: [ScriptField])

    /// The declaration's name.
    var name: String {
        switch self {
        case let .union(name, _, _), let .interface(name, _, _, _): name
        }
    }

    /// The names of the other declarations this one refers to, in order.
    var references: [String] {
        switch self {
        case .union: []
        case let .interface(_, _, _, fields): fields.flatMap(\.type.references)
        }
    }
}

// MARK: - Script literals

/// Literals and keys in the generated code.
enum ScriptLiteral {
    /// A JavaScript string literal with the given contents, such as `"up"`.
    static func string(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode(text), let literal = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return literal
    }

    /// A property key: the name itself when it's an identifier, otherwise a string literal.
    static func key(_ name: String) -> String {
        JavaScriptName.isIdentifier(name) ? name : string(name)
    }
}
