import Foundation
import WindowsLayer

// MARK: - UserRegistryKey

/// A key of the current user's part of the registry, under `HKEY_CURRENT_USER`, and its values.
///
/// It reads and writes on the calling thread, never on the windows' thread.
public struct UserRegistryKey: Sendable, Hashable {
    /// A value of a key, by its type in the registry.
    public enum Value: Sendable, Equatable {
        /// `REG_SZ`: a text, which ends at its first zero, if it has one.
        case string(String)

        /// `REG_EXPAND_SZ`: a text with environment variables, such as `%USERPROFILE%`, which aren't expanded.
        case expandableString(String)

        /// `REG_BINARY`: bytes.
        case binary(Data)

        /// `REG_DWORD`: a 32-bit number.
        case dword(UInt32)

        /// `REG_MULTI_SZ`: texts.
        ///
        /// A text with a zero ends at it. The registry's other readers, such as `regedit`, stop at the first empty
        /// text.
        case multiString([String])

        /// `REG_QWORD`: a 64-bit number.
        case qword(UInt64)
    }

    /// The path of the key, under `HKEY_CURRENT_USER`, such as `Software\Example\Clicker`.
    public let path: String

    /// Creates a key, which may not exist.
    ///
    /// - Parameter path: The path of the key, under `HKEY_CURRENT_USER`, such as `Software\Example\Clicker`.
    public init(path: String) {
        self.path = path
    }

    /// Reads the key's values, those of the types of ``Value``.
    ///
    /// - Returns: The values, by name; none if the key doesn't exist.
    /// - Throws: ``WindowsError`` if the key can't be read.
    public func values() throws(WindowsError) -> [String: Value] {
        var values: [String: Value] = [:]
        let result = path.withUTF16Text { path in
            withUnsafeMutablePointer(to: &values) { values in
                WLReadRegistryValues(path, receiveValue, values)
            }
        }
        if WindowsError(result: result).isFileNotFound {
            return [:]
        }
        try WindowsError.check(result)
        return values
    }

    /// Sets a value, and creates the key if it doesn't exist.
    ///
    /// - Parameters:
    ///   - value: The value.
    ///   - name: The value's name.
    /// - Throws: ``WindowsError`` if the value can't be set.
    public func setValue(_ value: Value, named name: String) throws(WindowsError) {
        let (type, bytes) = value.registryBytes
        let result = path.withUTF16Text { path in
            name.withUTF16Text { name in
                bytes.withUnsafeBytes { bytes in
                    WLWriteRegistryValue(path, name, type, bytes.baseAddress, bytes.count)
                }
            }
        }
        try WindowsError.check(result)
    }

    /// Deletes a value. A value or a key that doesn't exist is no failure.
    ///
    /// - Parameter name: The value's name.
    /// - Throws: ``WindowsError`` if the value can't be deleted.
    public func removeValue(named name: String) throws(WindowsError) {
        let result = path.withUTF16Text { path in
            name.withUTF16Text { name in
                WLDeleteRegistryValue(path, name)
            }
        }
        try WindowsError.check(result)
    }
}

/// Adds a value that the layer read to the dictionary at `context`.
private func receiveValue(
    _ context: UnsafeMutableRawPointer,
    _ name: UnsafePointer<UInt16>,
    _ type: WLRegistryType,
    _ bytes: UnsafeRawPointer,
    _ length: Int
) {
    let values = context.assumingMemoryBound(to: [String: UserRegistryKey.Value].self)
    values.pointee[String(utf16: name)] = UserRegistryKey.Value(type, Data(bytes: bytes, count: length))
}

// MARK: - UserRegistryKey.Value + Bytes

extension UserRegistryKey.Value {
    /// Reads a value from its type and its bytes, as the registry keeps them.
    init(_ type: WLRegistryType, _ bytes: Data) {
        switch type {
        case .string:
            self = .string(Self.text(bytes))
        case .expandableString:
            self = .expandableString(Self.text(bytes))
        case .binary:
            self = .binary(bytes)
        case .dword:
            self = .dword(Self.number(bytes, as: UInt32.self))
        case .multiString:
            self = .multiString(Self.texts(bytes))
        case .qword:
            self = .qword(Self.number(bytes, as: UInt64.self))
        }
    }

    /// The value's type and bytes, as the registry keeps them.
    var registryBytes: (WLRegistryType, Data) {
        switch self {
        case let .string(text):
            (.string, Self.bytes(of: [text]))
        case let .expandableString(text):
            (.expandableString, Self.bytes(of: [text]))
        case let .binary(bytes):
            (.binary, bytes)
        case let .dword(number):
            (.dword, withUnsafeBytes(of: number.littleEndian) { Data($0) })
        case let .multiString(texts):
            // Each text with its zero, and a zero after the last: one zero alone for none.
            (.multiString, Self.bytes(of: texts) + Data(count: 2))
        case let .qword(number):
            (.qword, withUnsafeBytes(of: number.littleEndian) { Data($0) })
        }
    }

    /// The text of a `REG_SZ` or `REG_EXPAND_SZ`'s bytes, which ends at its first zero, or at its last byte if it has
    /// none: the registry doesn't check that it has one.
    private static func text(_ bytes: Data) -> String {
        let units = utf16(bytes)
        return .init(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
    }

    /// The texts of a `REG_MULTI_SZ`'s bytes, each followed by a zero, with a zero after the last. The registry doesn't
    /// check them, so the last zeros may be missing.
    private static func texts(_ bytes: Data) -> [String] {
        var units = utf16(bytes)
        if units.last == 0 {
            units.removeLast()
        }
        var texts: [String] = []
        var start = 0
        for (index, unit) in units.enumerated() where unit == 0 {
            texts.append(String(decoding: units[start ..< index], as: UTF16.self))
            start = index + 1
        }
        if start < units.count {
            texts.append(String(decoding: units[start...], as: UTF16.self))
        }
        return texts
    }

    /// The UTF-16 units of bytes, little-endian, without a last byte that is alone.
    private static func utf16(_ bytes: Data) -> [UInt16] {
        stride(from: bytes.startIndex, to: bytes.endIndex - 1, by: 2).map { index in
            UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
        }
    }

    /// The bytes of texts, each followed by a zero, in UTF-16, little-endian.
    private static func bytes(of texts: [String]) -> Data {
        var bytes = Data()
        for text in texts {
            for unit in text.utf16 + [0] {
                bytes.append(UInt8(unit & 0xFF))
                bytes.append(UInt8(unit >> 8))
            }
        }
        return bytes
    }

    /// The number of a value's bytes, little-endian; zero if it has fewer bytes than the number.
    private static func number<Number: FixedWidthInteger>(_ bytes: Data, as type: Number.Type) -> Number {
        guard bytes.count >= MemoryLayout<Number>.size else {
            return 0
        }
        var number = Number.zero
        for (index, byte) in bytes.prefix(MemoryLayout<Number>.size).enumerated() {
            number |= Number(byte) << (8 * index)
        }
        return number
    }
}
