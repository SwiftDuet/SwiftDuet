import Foundation
import PathWorks

// MARK: - DistributableFormat

/// Target distributable format produced by `sd-cli bundle` (e.g. a macOS `.app` bundle or a Windows/Linux folder).
///
/// ``Bundler`` validates format prerequisites up front, compiles with format-supplied build flags, and invokes
/// ``assemble(_:at:)`` to populate the final distributable:
///
/// ```swift
/// let format: any DistributableFormat = LinuxElfFolder(
///     profile: profile,
///     options: options,
///     configurationDirectory: "/Projects/UUIDBar"
/// )
/// let destination = format.destination(in: "/Projects/UUIDBar/Distributables")    // the directory itself
/// ```
///
/// When ``archive`` is non-nil, ``Bundler`` assembles into a temporary directory and packs the archive into the output
/// directory.
protocol DistributableFormat {
    /// Resolved bundler profile.
    var profile: Profile { get }
    /// Configuration file directory used to resolve relative profile paths.
    var configurationDirectory: String { get }
    /// External tools required beyond `swift` and `git`.
    var requiredTools: [Tool] { get }
    /// Extra flags appended to `swift build`.
    var buildArguments: [String] { get }
    /// Input files referenced by the profile (with key paths) that must exist before building.
    var namedFiles: [(key: String, path: String)] { get }
    /// Platform-limitation warnings for profile options ignored or adjusted by this format.
    var warnings: [String] { get }
    /// Optional archive wrapper written to the output directory instead of leaving the raw distributable on disk.
    var archive: Archive? { get }

    /// Marker file name inside the output directory indicating an existing distributable that requires `--force` to
    /// replace (used by flat folder formats whose ``destination(in:)`` is `output` itself; `nil` for self-contained
    /// formats like app bundles).
    ///
    /// - Parameter product: Executable product being bundled.
    /// - Returns: Marker file name, or `nil`.
    func outputMarker(for product: PackageGraph.Product) -> String?

    /// Output path for the assembled distributable within `output`.
    ///
    /// - Parameter output: Absolute path to the output directory.
    /// - Returns: Absolute path to the distributable.
    func destination(in output: String) -> String

    /// Performs pre-build validation using resolved tools and version (such as verifying signing identities).
    ///
    /// - Parameters:
    ///   - toolbox: Resolved CLI tools.
    ///   - version: Expanded application version.
    /// - Throws: ``BundlerError`` if a prerequisite is missing or the version is invalid for this format.
    func checkBeforeBuilding(toolbox: Toolbox, version: AppVersion) throws(BundlerError)

    /// Assembles the distributable at `destination`.
    ///
    /// - Parameters:
    ///   - context: Build products and package context.
    ///   - destination: Empty target path for the distributable.
    /// - Throws: ``BundlerError`` if file operations or external tools fail.
    func assemble(_ context: AssemblyContext, at destination: String) throws(BundlerError)
}

extension DistributableFormat {
    /// No warnings by default.
    var warnings: [String] {
        []
    }

    /// No marker file by default (for formats creating a dedicated subdirectory in `output`).
    func outputMarker(for _: PackageGraph.Product) -> String? {
        nil
    }

    /// No extra pre-build checks by default.
    func checkBeforeBuilding(toolbox _: Toolbox, version _: AppVersion) throws(BundlerError) {
    }

    /// Resolves a profile-relative path against the configuration file's directory.
    func resolve(_ path: String) -> String {
        Paths.absolute(path, from: configurationDirectory)
    }
}

// MARK: - Shared steps

extension AssemblyContext {
    /// Copies the product's SwiftPM resource bundles into `directory` so `Bundle.module` finds them, stripping
    /// `.gitignore` files included by `.copy` resources.
    ///
    /// - Parameter directory: Existing destination directory.
    /// - Throws: ``BundlerError`` if enumerating or copying bundles fails.
    func copyResourceBundles(to directory: String) throws(BundlerError) {
        let bundles = try package.resourceBundles(among: FileSystem.contents(of: binDirectory), of: product)
        for bundle in bundles {
            let destination = directory.appendingPathComponent(bundle)
            try FileSystem.copy(binDirectory.appendingPathComponent(bundle), to: destination)
            try FileSystem.removeFiles(named: ".gitignore", in: destination)
            report(.progress("Copied the resource bundle \(bundle)"))
        }
    }

    /// Copies the required SwiftDuet licence files for `platform` into `directory` (creating `directory` if needed).
    ///
    /// - Parameters:
    ///   - platform: Target platform.
    ///   - directory: Destination directory for licence files.
    ///   - packsWithWrappe: Whether the executable is packed with `wrappe` (whose licence must then be included).
    /// - Throws: ``BundlerError`` if copying any licence file fails.
    func copyLicences(
        for platform: Platform,
        to directory: String,
        packsWithWrappe: Bool = false
    ) throws(BundlerError) {
        guard let swiftDuet = package.swiftDuet else {
            report(.warning("the package doesn't depend on SwiftDuet, so there are no licences of it to copy"))
            return
        }
        let source = swiftDuet.path.appendingPathComponents(["Licenses", Licences.directory(for: platform)])
        let files = Licences.files(
            for: platform,
            usesCassette: package.usesCassette(product),
            usesSwiftLog: swiftDuet.traits.contains("WithAppleSwiftLog"),
            packsWithWrappe: packsWithWrappe
        )
        try FileSystem.createDirectory(directory)
        for file in files {
            try FileSystem.copy(source.appendingPathComponent(file), to: directory.appendingPathComponent(file))
        }
        report(.progress("Copied the licences: \(files.joined(separator: ", "))"))
    }
}

// MARK: - SwiftToolchain

/// Introspects the Swift toolchain's target configuration.
enum SwiftToolchain {
    /// Returns the toolchain's Swift runtime library search directories from `swift -print-target-info` in declared
    /// order (e.g. `lib/swift/linux` first on Linux, or DLL directories on Windows).
    ///
    /// - Parameter swift: Absolute path to the `swift` executable.
    /// - Returns: Absolute runtime library directory paths.
    /// - Throws: ``BundlerError`` if invoking `swift` or decoding its output fails.
    static func runtimeLibraryPaths(swift: String) throws(BundlerError) -> [String] {
        struct TargetInfo: Decodable {
            struct Paths: Decodable {
                let runtimeLibraryPaths: [String]
            }

            let paths: Paths
        }
        let output = try Subprocess.run(swift, ["-print-target-info"])
        guard let info = try? JSONDecoder().decode(TargetInfo.self, from: Data(output.utf8)) else {
            throw BundlerError("swift -print-target-info doesn't give the directories of Swift's libraries")
        }
        return info.paths.runtimeLibraryPaths.map { Paths.absolute($0) }
    }
}
