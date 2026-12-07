// MARK: - Licences

/// The licence files of SwiftDuet's `Licenses` directory that go with an application.
///
/// `Licenses/README.md` says which: SwiftDuet's own always, LZ4's when the application uses cassettes, WebView2's on
/// Windows, swift-log's on Windows and Linux with the `WithAppleSwiftLog` trait, and wrappe's runner's on Windows and
/// Linux with `Packaging: wrappe`.
public enum Licences {
    /// The directory of a platform's files in `Licenses`.
    ///
    /// - Parameter platform: The platform.
    /// - Returns: `macOS`, `Windows` or `Linux`.
    public static func directory(for platform: Platform) -> String {
        platform.rawValue
    }

    /// The files an application needs.
    ///
    /// - Parameters:
    ///   - platform: The platform the application is for.
    ///   - usesCassette: Whether it uses the `Cassette` product.
    ///   - usesSwiftLog: Whether SwiftDuet has the `WithAppleSwiftLog` trait.
    ///   - packsWithWrappe: Whether the executable is packed with wrappe, whose runner, with what it contains, goes
    /// with the application, on Windows and Linux.
    /// - Returns: The files' names, in the platform's directory.
    public static func files(
        for platform: Platform,
        usesCassette: Bool,
        usesSwiftLog: Bool,
        packsWithWrappe: Bool = false
    ) -> [String] {
        var files = ["SwiftDuet.txt"]
        if platform == .windows {
            files.append("WebView2.txt")
        }
        if usesCassette {
            files.append("LZ4.txt")
        }
        if usesSwiftLog, platform != .macOS {
            files += ["SwiftLog.txt", "SwiftLogNotice.txt"]
        }
        if packsWithWrappe, platform != .macOS {
            files.append("Wrappe.txt")
        }
        return files
    }
}
