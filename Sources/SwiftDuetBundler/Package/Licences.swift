// MARK: - Licences

/// Licence files from SwiftDuet's `Licenses` directory required by bundled applications.
///
/// As documented in `Licenses/README.md`: SwiftDuet's licence is always included; LZ4's when using cassettes;
/// WebView2's on Windows; swift-log's on Windows and Linux with `WithAppleSwiftLog`; and wrappe's on Windows and Linux
/// when using `Packaging: wrappe`.
public enum Licences {
    /// Subdirectory in `Licenses` containing files for `platform`.
    ///
    /// - Parameter platform: Target platform.
    /// - Returns: `macOS`, `Windows`, or `Linux`.
    public static func directory(for platform: Platform) -> String {
        platform.rawValue
    }

    /// Returns the licence file names required for an application with the given configuration.
    ///
    /// - Parameters:
    ///   - platform: Target platform.
    ///   - usesCassette: Whether the application depends on the `Cassette` product.
    ///   - usesSwiftLog: Whether SwiftDuet uses the `WithAppleSwiftLog` trait.
    ///   - packsWithWrappe: Whether the executable is packed with `wrappe` on Windows or Linux.
    /// - Returns: Required licence file names within the platform directory.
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
