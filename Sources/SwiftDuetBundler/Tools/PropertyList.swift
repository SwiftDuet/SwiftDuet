import Foundation

// MARK: - PropertyList

/// Reads and writes the property lists whose root is a dictionary, such as an `Info.plist` or entitlements.
enum PropertyList {
    /// Returns the dictionary of the property list in `data`, in any format, or `nil` if it isn't one.
    static func dictionary(in data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// Serialises `dictionary` as an XML property list.
    ///
    /// - Parameters:
    ///   - dictionary: The property list.
    ///   - what: What it is, for the message if it can't be written, such as `the Info.plist`.
    /// - Returns: The property list's contents.
    /// - Throws: ``BundlerError`` if `dictionary` holds a value that a property list can't.
    static func data(_ dictionary: [String: Any], of what: String) throws(BundlerError) -> Data {
        do {
            return try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0)
        }
        catch {
            throw BundlerError("\(what) can't be written: \(error.localizedDescription)")
        }
    }
}
