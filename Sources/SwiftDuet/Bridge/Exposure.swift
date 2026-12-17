import Foundation

// MARK: - __SwiftDuetRegistry

/// Collects the state, methods, and questions a window exposes to JavaScript.
///
/// Used by `@Exposed` generated code; not intended for direct use.
public struct __SwiftDuetRegistry {
    struct Tell {
        /// The name in JavaScript.
        let name: String
        /// The Swift property's name.
        let property: String
        /// The class declaring the property.
        let owner: String
        let value: @MainActor (Window) -> any Encodable
    }

    struct Invocable {
        /// The name in JavaScript.
        let name: String
        /// The Swift method signature, such as `click(direction:)`.
        let method: String
        /// The class declaring the member.
        let owner: String
        /// Parameter names accepted by the method.
        let keys: Set<String>
        /// Decodes the `args` payload of an `invoke` message.
        let arguments: (KeyedDecodingContainer<StringKey>) throws -> Any
        /// Invokes the method on a window using previously decoded arguments and returns the result.
        let call: @MainActor (Window, Any) throws -> any Encodable
    }

    struct Question {
        /// The Swift method signature, such as `confirm(title:)`.
        let method: String
        /// The class declaring the member.
        let owner: String
    }

    private(set) var tells: [Tell] = []
    private(set) var invocables: [String: Invocable] = [:]
    /// `@Ask` questions keyed by JavaScript name, tracked only to detect duplicate names.
    private(set) var questions: [String: Question] = [:]
    /// Duplicate JavaScript names across a class and its superclasses.
    private(set) var repeatedNames: [String] = []

    /// Creates an empty registry.
    init() {
    }

    /// Registers a `@Tell` property.
    ///
    /// Called by `@Exposed` generated code; do not call directly.
    ///
    /// - Parameters:
    ///   - name: The property's JavaScript name.
    ///   - property: The property's Swift name, used in error messages.
    ///   - type: The class declaring the property.
    ///   - value: Closure that reads the current value from an instance of `type`.
    public mutating func tell<W: Window>(
        _ name: String,
        property: String,
        of type: W.Type,
        _ value: @escaping @MainActor (W) -> some Encodable
    ) {
        let tell = Tell(name: name, property: property, owner: String(describing: W.self)) { window in
            value(window as! W)
        }
        if let index = tells.firstIndex(where: { $0.name == name }) {
            let other = tells[index]
            repeatedNames.append(
                "\(tell.owner): the JavaScript name '\(name)' of the @Tell property '\(property)' is already used by "
                    + "the property '\(other.property)' of \(other.owner)"
            )
            tells[index] = tell
        }
        else {
            tells.append(tell)
        }
    }

    /// Registers an `@Invocable` method.
    ///
    /// Called by `@Exposed` generated code; do not call directly.
    ///
    /// - Parameters:
    ///   - name: The method's JavaScript name.
    ///   - method: The method's Swift signature (such as `click(direction:)`), used in error messages.
    ///   - type: The class declaring the method.
    ///   - keys: Argument names accepted by the method.
    ///   - arguments: Generated type used to decode the method's arguments.
    ///   - perform: Closure that executes the method on an instance of `type` and returns its result.
    public mutating func invocable<W: Window, Arguments: Decodable>(
        _ name: String,
        method: String,
        of type: W.Type,
        keys: [String],
        arguments: Arguments.Type,
        _ perform: @escaping @MainActor (W, Arguments) throws -> any Encodable
    ) {
        let invocable = Invocable(
            name: name,
            method: method,
            owner: String(describing: W.self),
            keys: Set(keys),
            arguments: { try $0.decode(Arguments.self, forKey: StringKey("args")) },
            call: { window, arguments in try perform(window as! W, arguments as! Arguments) }
        )
        if let other = invocables[name] {
            repeatedNames.append(
                "\(invocable.owner): the JavaScript name '\(name)' of the @Invocable method '\(method)' is already "
                    + "used by the method '\(other.method)' of \(other.owner)"
            )
        }
        invocables[name] = invocable
    }

    /// Registers an `@Ask` question.
    ///
    /// Called by `@Exposed` generated code; do not call directly.
    ///
    /// - Parameters:
    ///   - name: The question's JavaScript name.
    ///   - method: The method's Swift signature (such as `confirm(title:)`), used in error messages.
    ///   - type: The class declaring the method.
    public mutating func question<W: Window>(_ name: String, method: String, of type: W.Type) {
        let question = Question(method: method, owner: String(describing: W.self))
        if let other = questions[name] {
            repeatedNames.append(
                "\(question.owner): the JavaScript name '\(name)' of the @Ask method '\(method)' is already used by "
                    + "the method '\(other.method)' of \(other.owner)"
            )
        }
        questions[name] = question
    }
}

// MARK: - __SwiftDuetNull

/// Sentinel value returned to JavaScript by `Void` `@Invocable` methods, encoding as `null`.
///
/// Used by `@Exposed` generated code; not intended for direct use.
public struct __SwiftDuetNull: Encodable {
    /// Creates a null sentinel value.
    public init() {
    }

    /// Encodes `null`.
    ///
    /// - Parameter encoder: The encoder to write to.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encodeNil()
    }
}

/// Returns whether a `@Tell` property's value has changed.
///
/// Used by `@Tell` generated code; not intended for direct use.
public func __swiftDuetHasChanged<Value: Equatable>(_ old: Value, _ new: Value) -> Bool {
    old != new
}

// MARK: - Exposure

/// The complete exposure table for a window class, including inherited members.
@MainActor
struct Exposure {
    let tells: [__SwiftDuetRegistry.Tell]
    let invocables: [String: __SwiftDuetRegistry.Invocable]

    private static var cache: [ObjectIdentifier: Exposure] = [:]

    /// Returns the exposure table for `type`, building and validating it on first access.
    static func of(_ type: Window.Type) -> Exposure {
        let id = ObjectIdentifier(type)
        if let exposure = cache[id] {
            return exposure
        }
        var registry = __SwiftDuetRegistry()
        type.__swiftDuetRegister(&registry)
        for problem in registry.repeatedNames {
            programmingError(problem)
        }
        let exposure = Exposure(tells: registry.tells, invocables: registry.invocables)
        cache[id] = exposure
        return exposure
    }
}
