import Foundation
import WindowsLayer

// MARK: - UserRegistryKey

/// A registry key under `HKEY_CURRENT_USER` and its values.
///
/// Reads and writes run synchronously on the calling thread, never on the windows thread.
struct UserRegistryKey: Sendable, Hashable {
    /// A registry value typed by its Windows Registry kind.
    enum Value: Sendable, Equatable {
        /// `REG_SZ`: null-terminated string (truncated at the first null character if present).
        case string(String)

        /// `REG_EXPAND_SZ`: string containing unexpanded environment variables (e.g. `%USERPROFILE%`).
        case expandableString(String)

        /// `REG_BINARY`: raw binary data.
        case binary(Data)

        /// `REG_DWORD`: 32-bit unsigned integer.
        case dword(UInt32)

        /// `REG_MULTI_SZ`: array of strings.
        ///
        /// Strings containing a null character are truncated there; external tools such as `regedit` also stop at the
        /// first empty string.
        case multiString([String])

        /// `REG_QWORD`: 64-bit unsigned integer.
        case qword(UInt64)
    }

    /// Registry subkey path under `HKEY_CURRENT_USER` (for example, `Software\Example\Clicker`).
    let path: String

    /// Creates a handle for the subkey at `path` (which need not exist yet).
    ///
    /// - Parameter path: Registry subkey path under `HKEY_CURRENT_USER`.
    init(path: String) {
        self.path = path
    }

    /// Reads all supported values stored under this key.
    ///
    /// - Returns: Values keyed by name, or `[:]` if the key does not exist.
    /// - Throws: ``WindowsError`` if reading fails.
    func values() throws(WindowsError) -> [String: Value] {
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

    /// Writes `value` under `name`, creating the key if it does not exist.
    ///
    /// - Parameters:
    ///   - value: Value to write.
    ///   - name: Value name.
    /// - Throws: ``WindowsError`` if writing fails.
    func setValue(_ value: Value, named name: String) throws(WindowsError) {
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

    /// Deletes the value named `name`. Succeeds if the key or value does not exist.
    ///
    /// - Parameter name: Value name.
    /// - Throws: ``WindowsError`` if deletion fails.
    func removeValue(named name: String) throws(WindowsError) {
        let result = path.withUTF16Text { path in
            name.withUTF16Text { name in
                WLDeleteRegistryValue(path, name)
            }
        }
        try WindowsError.check(result)
    }
}

/// C callback appending an enumerated registry value to the dictionary pointer in `context`.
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
    /// Decodes a registry value from its raw `WLRegistryType` and byte payload.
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

    /// Encodes the value as a `(WLRegistryType, Data)` pair in registry wire format.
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
            // Null-terminate each string and append a final trailing null (or a single null pair for an empty list).
            (.multiString, Self.bytes(of: texts) + Data(count: 2))
        case let .qword(number):
            (.qword, withUnsafeBytes(of: number.littleEndian) { Data($0) })
        }
    }

    /// Decodes a `REG_SZ` or `REG_EXPAND_SZ` payload up to its first null terminator (the registry does not guarantee
    /// one is present).
    private static func text(_ bytes: Data) -> String {
        let units = utf16(bytes)
        return .init(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
    }

    /// Decodes a `REG_MULTI_SZ` payload of null-separated UTF-16 strings (handling missing trailing null terminators).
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

    /// Decodes little-endian UTF-16 code units from `bytes`, ignoring any trailing odd byte.
    private static func utf16(_ bytes: Data) -> [UInt16] {
        stride(from: bytes.startIndex, to: bytes.endIndex - 1, by: 2).map { index in
            UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
        }
    }

    /// Encodes `texts` as null-terminated little-endian UTF-16 code units.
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

    /// Decodes a little-endian integer of `type` from `bytes`, returning `0` if `bytes` is shorter than `type`.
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
