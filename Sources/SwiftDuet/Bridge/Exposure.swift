import Foundation

// MARK: - __SwiftDuetRegistry

/// Collects the state, methods and questions that a window exposes to JavaScript.
///
/// Used by the code that `@Exposed` generates. Not meant to be used directly.
public struct __SwiftDuetRegistry {
    struct Tell {
        /// The name in JavaScript.
        let name: String
        /// The Swift property's name.
        let property: String
        /// The class that declares the property.
        let owner: String
        let value: @MainActor (Window) -> any Encodable
    }

    struct Invocable {
        /// The name in JavaScript.
        let name: String
        /// The Swift method, such as `click(direction:)`.
        let method: String
        /// The class that declares the method.
        let owner: String
        /// The names of the arguments the method accepts.
        let keys: Set<String>
        let call: @MainActor (Window, Data, JSONDecoder) throws(InvocationFailure) -> any Encodable
    }

    struct Question {
        /// The Swift method, such as `confirm(title:)`.
        let method: String
        /// The class that declares the method.
        let owner: String
    }

    private(set) var tells: [Tell] = []
    private(set) var invocables: [String: Invocable] = [:]
    /// The `@Ask` questions, by JavaScript name. They are only kept to find repeated names.
    private(set) var questions: [String: Question] = [:]
    /// JavaScript names repeated between a class and its superclasses.
    private(set) var repeatedNames: [String] = []

    /// Creates an empty registry.
    init() {
    }

    /// Registers a `@Tell` property.
    ///
    /// Called by the code that `@Exposed` generates. Don't call this method yourself.
    ///
    /// - Parameters:
    ///   - name: The property's name in JavaScript.
    ///   - property: The property's name in Swift, for error messages.
    ///   - type: The class that declares the property.
    ///   - value: A closure that reads the property's current value from a window of that class.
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
    /// Called by the code that `@Exposed` generates. Don't call this method yourself.
    ///
    /// - Parameters:
    ///   - name: The method's name in JavaScript.
    ///   - method: The method's Swift name with its labels, such as `click(direction:)`, for error messages.
    ///   - type: The class that declares the method.
    ///   - keys: The names of the arguments the method accepts.
    ///   - arguments: The generated structure that decodes the method's arguments.
    ///   - perform: A closure that calls the method on a window of that class and returns its result.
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
            keys: Set(keys)
        ) { window, message, decoder throws(InvocationFailure) in
            let arguments: Arguments
            do {
                arguments = try decoder.decode(ArgumentsEnvelope<Arguments>.self, from: message).args
            }
            catch {
                throw .arguments(error)
            }
            do {
                return try perform(window as! W, arguments)
            }
            catch {
                throw .thrown(error)
            }
        }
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
    /// Called by the code that `@Exposed` generates. Don't call this method yourself.
    ///
    /// - Parameters:
    ///   - name: The question's name in JavaScript.
    ///   - method: The method's Swift name with its labels, such as `confirm(title:)`, for error messages.
    ///   - type: The class that declares the method.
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

// MARK: - InvocationFailure

enum InvocationFailure: Error {
    /// The arguments could not be decoded: a programming error in the frontend.
    case arguments(any Error)
    /// The method threw: a business error, which rejects the `Promise`.
    case thrown(any Error)
}

/// The arguments of an `invoke` message. The other keys were already checked.
private struct ArgumentsEnvelope<Arguments: Decodable>: Decodable {
    let args: Arguments
}

// MARK: - __SwiftDuetNull

/// The value returned to JavaScript by methods that return nothing. Encodes as `null`.
///
/// Used by the code that `@Exposed` generates. Not meant to be used directly.
public struct __SwiftDuetNull: Encodable {
    /// Creates the value.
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

/// Whether a `@Tell` property's value has changed.
///
/// Used by the code that `@Tell` generates. Not meant to be used directly.
public func __swiftDuetHasChanged<Value: Equatable>(_ old: Value, _ new: Value) -> Bool {
    old != new
}

// MARK: - Exposure

/// The complete table of a window class, including what it inherits.
@MainActor
struct Exposure {
    let tells: [__SwiftDuetRegistry.Tell]
    let invocables: [String: __SwiftDuetRegistry.Invocable]

    private static var cache: [ObjectIdentifier: Exposure] = [:]

    /// The table of `type`. It is built, and checked, the first time the class is used.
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
