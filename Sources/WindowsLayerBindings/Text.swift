// MARK: - String + UTF-16

extension String {
    /// Creates a text from one of the layer's.
    init(utf16 text: UnsafePointer<UInt16>) {
        self.init(decodingCString: text, as: UTF16.self)
    }

    /// Creates a text from one of the layer's, or `nil` if there's none.
    init?(utf16 text: UnsafePointer<UInt16>?) {
        guard let text else {
            return nil
        }
        self.init(utf16: text)
    }

    /// Passes the text to `body` as the layer takes it.
    func withUTF16Text<Result>(_ body: (UnsafePointer<UInt16>) throws -> Result) rethrows -> Result {
        try withCString(encodedAs: UTF16.self, body)
    }
}

// MARK: - Texts

/// Texts as the layer takes them, for as long as this object lives.
final class Texts {
    /// The texts' memory.
    private var buffers: [UnsafeMutablePointer<UInt16>] = []

    deinit {
        for buffer in buffers {
            buffer.deallocate()
        }
    }

    /// Adds a text.
    func add(_ text: String) -> UnsafePointer<UInt16> {
        let units = Array(text.utf16) + [0]
        let buffer = UnsafeMutablePointer<UInt16>.allocate(capacity: units.count)
        buffer.initialize(from: units, count: units.count)
        buffers.append(buffer)
        return UnsafePointer(buffer)
    }

    /// Adds a text, if there's one.
    func add(_ text: String?) -> UnsafePointer<UInt16>? {
        text.map { add($0) }
    }
}
