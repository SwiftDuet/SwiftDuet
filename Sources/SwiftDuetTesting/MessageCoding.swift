#if DEBUG
    import Foundation
    import SwiftDuet

    // MARK: - MessageCoding

    /// Encodes and decodes bridge JSON messages using SwiftDuet's bridge rules (including ISO 8601 dates).
    ///
    /// Generated `TestPage` members do not constrain types to `Codable` at compile time; instead, attempting to encode
    /// or decode a non-conforming type at runtime throws a descriptive ``TestPageError``.
    ///
    /// Each ``TestPage`` owns its own instance and uses it exclusively on the main actor.
    final class MessageCoding {
        /// The encoder, with the bridge's rules.
        private let encoder = TestingJSON.makeEncoder()
        /// The decoder, with the bridge's rules.
        private let decoder = TestingJSON.makeDecoder()

        /// Returns `value` in JSON.
        ///
        /// - Parameters:
        ///   - value: The value.
        ///   - subject: What the value is, for the error, such as `the argument 'soda' of 'buy'`.
        /// - Throws: ``TestPageError`` if the value isn't `Encodable` or can't be represented in JSON.
        func encode<Value>(_ value: Value, subject: @autoclosure () -> String) throws -> String {
            guard let type = Value.self as? any Encodable.Type else {
                throw TestPageError("\(subject()) is a \(Value.self), which isn't Encodable; make it Codable")
            }
            /// Encodes `value` as the `Encodable` type that it is.
            func encode<Known: Encodable>(as _: Known.Type) throws -> Data {
                try encoder.encode(value as! Known)
            }
            do {
                return try String(decoding: encode(as: type), as: UTF8.self)
            }
            catch {
                throw TestPageError("\(subject()) can't be represented in JSON: \(TestingJSON.describe(error))")
            }
        }

        /// Returns the value at `path` in the message `data`, such as `["values", "credit"]`.
        ///
        /// - Parameters:
        ///   - type: The value's type.
        ///   - path: The keys of the objects that lead to the value, from the message's.
        ///   - data: The message.
        ///   - subject: What the value is, for the error, such as `the value of 'credit'`.
        /// - Throws: ``TestPageError`` if the type isn't `Decodable` or the value isn't one.
        func decode<Value>(
            _ type: Value.Type,
            at path: [String],
            in data: Data,
            subject: @autoclosure () -> String
        ) throws -> Value {
            guard let decodable = Value.self as? any Decodable.Type else {
                throw TestPageError("\(subject()) is a \(Value.self), which isn't Decodable; make it Codable")
            }
            /// Decodes the value as the `Decodable` type that it is.
            func decode<Known: Decodable>(as _: Known.Type) throws -> Value {
                decoder.userInfo[Located<Known>.pathKey] = path
                return try decoder.decode(Located<Known>.self, from: data).value as! Value
            }
            do {
                return try decode(as: decodable)
            }
            catch {
                throw TestPageError("\(subject()) isn't a \(Value.self): \(TestingJSON.describe(error))")
            }
        }

        /// Returns what `read` makes of the arguments of the question `data`, the object at its `args` key.
        ///
        /// - Parameters:
        ///   - data: An `ask` message.
        ///   - name: The question's name, for the error.
        ///   - read: Reads the arguments, by their names.
        /// - Throws: ``TestPageError`` if an argument isn't of the type that `read` expects.
        func arguments<Arguments>(
            of data: Data,
            name: String,
            read: (__TestPageAskArguments) throws -> Arguments
        ) throws -> Arguments {
            try withoutActuallyEscaping(read) { read in
                let reader = ArgumentsReader { try read($0) }
                decoder.userInfo[ArgumentsReader.key] = reader
                defer { decoder.userInfo[ArgumentsReader.key] = nil }
                do {
                    return try decoder.decode(ReadArguments.self, from: data).value as! Arguments
                }
                catch let error as TestPageError {
                    throw error
                }
                catch {
                    throw TestPageError(
                        "the arguments of the question '\(name)' can't be read: \(TestingJSON.describe(error))"
                    )
                }
            }
        }
    }

    // MARK: - Located

    /// The value at a path in a message, which the decoder's `userInfo` gives.
    private struct Located<Value: Decodable>: Decodable {
        /// The key of the path, an array of strings, in the decoder's `userInfo`.
        static var pathKey: CodingUserInfoKey {
            CodingUserInfoKey(rawValue: "SwiftDuetTesting.path")!
        }

        /// The value.
        let value: Value

        /// Decodes the value at the path that the decoder's `userInfo` gives.
        init(from decoder: any Decoder) throws {
            let path = decoder.userInfo[Self.pathKey] as? [String] ?? []
            var container = try decoder.container(keyedBy: StringKey.self)
            for key in path.dropLast() {
                container = try container.nestedContainer(keyedBy: StringKey.self, forKey: StringKey(key))
            }
            value = try container.decode(Value.self, forKey: StringKey(path.last ?? ""))
        }
    }

    // MARK: - ReadArguments

    /// What an ``ArgumentsReader`` makes of the arguments of a question.
    private struct ReadArguments: Decodable {
        /// What the reader made.
        let value: Any

        /// Reads the `args` object of the message with the reader in the decoder's `userInfo`.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: StringKey.self)
            let arguments = try container.nestedContainer(keyedBy: StringKey.self, forKey: StringKey("args"))
            guard let reader = decoder.userInfo[ArgumentsReader.key] as? ArgumentsReader else {
                throw TestPageError("the test page has no reader for the arguments")
            }
            value = try reader.read(__TestPageAskArguments(container: arguments))
        }
    }

    /// Reads the arguments of a question, during ``MessageCoding/arguments(of:name:read:)``.
    ///
    /// It's in the decoder's `userInfo`, which must be `Sendable`, while the decoder is used on the main actor only.
    private final class ArgumentsReader: @unchecked Sendable {
        /// The key of the reader in the decoder's `userInfo`.
        static let key = CodingUserInfoKey(rawValue: "SwiftDuetTesting.arguments")!

        /// Reads the arguments.
        let read: (__TestPageAskArguments) throws -> Any

        /// Creates a reader.
        init(read: @escaping (__TestPageAskArguments) throws -> Any) {
            self.read = read
        }
    }

    // MARK: - StringKey

    /// A key of a JSON object.
    struct StringKey: CodingKey {
        let stringValue: String

        /// Keys aren't integers.
        var intValue: Int? {
            nil
        }

        /// Creates the key `stringValue`.
        init(_ stringValue: String) {
            self.stringValue = stringValue
        }

        /// Creates the key `stringValue`.
        init?(stringValue: String) {
            self.stringValue = stringValue
        }

        /// Keys aren't integers.
        init?(intValue _: Int) {
            nil
        }
    }

    // MARK: - __TestPageArgument

    /// A named argument passed by plugin-generated ``TestPage/invoke`` methods.
    ///
    /// Not intended for direct use.
    public struct __TestPageArgument {
        /// The argument's JavaScript key.
        let key: String
        /// Encodes the argument to JSON using the given coder and method name.
        let encode: (MessageCoding, String) throws -> String

        /// Creates a named invocation argument.
        ///
        /// - Parameters:
        ///   - key: The argument's JavaScript name.
        ///   - value: The argument value.
        public init(_ key: String, _ value: some Any) {
            self.key = key
            encode = { coding, method in
                try coding.encode(value, subject: "the argument '\(key)' of '\(method)'")
            }
        }
    }

    // MARK: - __TestPageAskArguments

    /// Decodes the arguments of an `@Ask` question for plugin-generated ``TestPage/answer`` and ``TestPage/question``
    /// methods.
    ///
    /// Not intended for direct use.
    public struct __TestPageAskArguments {
        /// The decoding container for the `args` object of the `ask` message.
        let container: KeyedDecodingContainer<StringKey>

        /// Decodes the argument with JavaScript name `key`.
        ///
        /// Missing keys decode as `nil` when `Value` is optional, matching JavaScript's `undefined`.
        ///
        /// - Parameters:
        ///   - key: The argument's JavaScript name.
        ///   - type: The expected Swift type.
        /// - Throws: ``TestPageError`` if `Value` is not `Decodable`, or a decoding error if the value does not match.
        public func decode<Value>(_ key: String, as type: Value.Type = Value.self) throws -> Value {
            guard let decodable = Value.self as? any Decodable.Type else {
                throw TestPageError("the argument '\(key)' is a \(Value.self), which isn't Decodable; make it Codable")
            }
            if !container.contains(StringKey(key)), let optional = Value.self as? any ExpressibleByNilLiteral.Type {
                return optional.init(nilLiteral: ()) as! Value
            }
            /// Decodes the argument as the `Decodable` type that it is.
            func decode<Known: Decodable>(as _: Known.Type) throws -> Value {
                try container.decode(Known.self, forKey: StringKey(key)) as! Value
            }
            return try decode(as: decodable)
        }
    }
#endif
