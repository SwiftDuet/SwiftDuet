import PathWorks

// MARK: - LicencesOptions

/// What the profile's `Licenses` key chooses: whether SwiftDuet's licenses go with the application, and the files and
/// directories to copy beside them.
///
/// ```yaml
/// Licenses:
///   SwiftDuetLicenses: true        # the default
///   Copy:
///     - ThirdParty/Licenses        # the contents of the directory
///     - Artwork/LICENSE.txt        # one file
/// ```
///
/// A Boolean stands for `SwiftDuetLicenses`: `Licenses: false` is `Licenses: {SwiftDuetLicenses: false}`.
public struct LicencesOptions: Equatable, Sendable {
    /// Whether the licenses of what SwiftDuet brings are copied (`SwiftDuetLicenses`, `true` by default).
    public var swiftDuetLicences: Bool
    /// Files and directories to copy (`Copy`), relative to the configuration file's directory: a file is copied as it
    /// is, and a directory's contents, subdirectories included, go directly into the licenses' directory.
    public var copy: [String]

    /// Creates the options, by default those of a profile without `Licenses`.
    public init(swiftDuetLicences: Bool = true, copy: [String] = []) {
        self.swiftDuetLicences = swiftDuetLicences
        self.copy = copy
    }

    /// Reads the already validated value of `Licenses`.
    ///
    /// - Parameters:
    ///   - value: The key's value, or `nil` if the profile hasn't got it.
    ///   - path: Dot-separated path of the key for diagnostics (such as `Mac.Licenses`).
    /// - Throws: ``BundlerError`` if an element of `Copy` is empty.
    init(_ value: ConfigValue?, path: String) throws(BundlerError) {
        self.init()
        if let flag = value?.bool {
            swiftDuetLicences = flag
        }
        else if let mapping = value?.mapping {
            swiftDuetLicences = mapping["SwiftDuetLicenses"]?.bool ?? true
            copy = mapping["Copy"]?.texts ?? []
            guard !copy.contains(where: \.isEmpty) else {
                throw BundlerError("\(path).Copy has an empty path")
            }
        }
    }
}

// MARK: - Licenses

/// License files from SwiftDuet's `Licenses` directory required by bundled applications.
///
/// As documented in `Licenses/README.md`: SwiftDuet's license is always included; LZ4's when using cassettes; those of
/// Yams, LibYAML and PathWorks when using the `SwiftDuetBundler` product; WebView2's on Windows; swift-log's on Windows
/// and Linux with `WithAppleSwiftLog`; and wrappe's on Windows and Linux when using `Packaging: wrappe`. What the
/// profile's `Licenses: Copy` names is copied beside them.
public enum Licences {
    /// Subdirectory in `Licenses` containing files for `platform`.
    ///
    /// - Parameter platform: Target platform.
    /// - Returns: `macOS`, `Windows`, or `Linux`.
    public static func directory(for platform: Platform) -> String {
        platform.rawValue
    }

    /// Returns the license file names required for an application with the given configuration.
    ///
    /// - Parameters:
    ///   - platform: Target platform.
    ///   - usesCassette: Whether the application depends on the `Cassette` product.
    ///   - usesSwiftLog: Whether SwiftDuet uses the `WithAppleSwiftLog` trait.
    ///   - usesBundler: Whether the application depends on the `SwiftDuetBundler` product.
    ///   - packsWithWrappe: Whether the executable is packed with `wrappe` on Windows or Linux.
    /// - Returns: Required license file names within the platform directory.
    public static func files(
        for platform: Platform,
        usesCassette: Bool,
        usesSwiftLog: Bool,
        usesBundler: Bool = false,
        packsWithWrappe: Bool = false
    ) -> [String] {
        var files = ["SwiftDuet.txt"]
        if platform == .windows {
            files.append("WebView2.txt")
        }
        if usesCassette {
            files.append("LZ4.txt")
        }
        if usesBundler {
            files += ["LibYAML.txt", "PathWorks.txt", "Yams.txt"]
        }
        if usesSwiftLog, platform != .macOS {
            files += ["SwiftLog.txt", "SwiftLogNotice.txt"]
        }
        if packsWithWrappe, platform != .macOS {
            files.append("Wrappe.txt")
        }
        return files
    }

    /// Returns the files that `Licenses: Copy` brings, each with the path it has in the licenses' directory.
    ///
    /// A file goes in under its own name, and a directory's contents under their paths inside it.
    ///
    /// - Parameter items: Absolute paths of the files and directories that exist.
    /// - Returns: Each file's destination, relative to the licenses' directory, and its source.
    /// - Throws: ``BundlerError`` if a directory can't be read.
    static func copiedFiles(of items: [String]) throws(BundlerError) -> [(destination: String, source: String)] {
        var files: [(destination: String, source: String)] = []
        for item in items {
            if FileSystem.isDirectory(item) {
                for relative in try FileSystem.files(below: item) {
                    files.append((relative, item.appendingPathComponent(relative)))
                }
            }
            else {
                files.append((item.fileName, item))
            }
        }
        return files
    }

    /// Checks that no two files of `Licenses: Copy`, and none of them and the licenses of `reserved`, would be written
    /// to the same place, which no platform's file system tells apart in the case of letters either.
    ///
    /// - Parameters:
    ///   - copied: The files that `Copy` brings, from ``copiedFiles(of:)``.
    ///   - reserved: Names of the licenses of SwiftDuet that go in the same directory.
    ///   - occupied: Other names already in the directory, each with what it is, such as a disk image's bundle.
    ///   - key: Dot-separated path of `Copy` for diagnostics (such as `Mac.Licenses.Copy`).
    /// - Throws: ``BundlerError`` naming the two sources that clash.
    static func checkNoClash(
        _ copied: [(destination: String, source: String)],
        reserved: [String] = [],
        occupied: [(destination: String, source: String)] = [],
        key: String
    ) throws(BundlerError) {
        var taken: [(destination: String, source: String)] = reserved.map { ($0, "SwiftDuet's license \($0)") }
            + occupied
        for file in copied {
            let name = file.destination.lowercased()
            if let other = taken.first(where: { other in
                let existing = other.destination.lowercased()
                return existing == name || existing.hasPrefix(name + "/") || name.hasPrefix(existing + "/")
            }) {
                throw BundlerError(
                    "\(key) would write \(file.destination) from \(file.source), and \(other.destination) from "
                        + "\(other.source), into the same place: rename one"
                )
            }
            taken.append(file)
        }
    }
}
