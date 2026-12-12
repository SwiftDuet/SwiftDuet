import Foundation
import PathWorks

// MARK: - DistributableFormat

/// A distributable that sd-cli bundle makes, such as an application bundle for macOS or a folder for Windows or Linux.
///
/// ``Bundler`` checks what the format needs before building, builds with the arguments the format adds, and then lets
/// it assemble the distributable from the build's products:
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
/// With an ``archive``, ``Bundler`` lets the format assemble the distributable in a temporary directory, which the
/// archive packs into the output directory.
protocol DistributableFormat {
    /// The profile.
    var profile: Profile { get }
    /// The directory of the configuration file, which the profile's paths are relative to.
    var configurationDirectory: String { get }
    /// The tools the profile needs, besides `swift` and `git`.
    var requiredTools: [Tool] { get }
    /// The arguments that the format adds to `swift build`.
    var buildArguments: [String] { get }
    /// The files the profile names, with their keys, which must exist before anything is built.
    var namedFiles: [(key: String, path: String)] { get }
    /// What the format does differently from what the profile asks, because the platform can't, as warnings.
    var warnings: [String] { get }
    /// The archive the distributable is packed into, which the output directory then holds instead of it, or `nil` to
    /// leave the distributable there.
    var archive: Archive? { get }

    /// The file that shows that the output directory holds a distributable of the profile, which only `--force`
    /// replaces, for a format made in the output directory itself, whose ``destination(in:)`` is that directory;
    /// `nil` for a format made inside it, such as a bundle.
    ///
    /// - Parameter product: The product the distributable is made of, whose name can name the file.
    /// - Returns: The file's name in the output directory, or `nil`.
    func outputMarker(for product: PackageGraph.Product) -> String?

    /// The distributable's location in an output directory.
    ///
    /// - Parameter output: The absolute path of the output directory.
    /// - Returns: The absolute path of the distributable.
    func destination(in output: String) -> String

    /// Checks, before building, what the tools and the version can tell of the profile, such as a signing identity.
    ///
    /// - Parameters:
    ///   - toolbox: The tools found.
    ///   - version: The version, with its macros replaced.
    /// - Throws: ``BundlerError`` if something the profile needs isn't there, or the version doesn't fit the format.
    func checkBeforeBuilding(toolbox: Toolbox, version: AppVersion) throws(BundlerError)

    /// Makes the distributable.
    ///
    /// - Parameters:
    ///   - context: The build and the package.
    ///   - destination: The distributable's location, where nothing is.
    /// - Throws: ``BundlerError`` if a file can't be copied or written, or a tool fails.
    func assemble(_ context: AssemblyContext, at destination: String) throws(BundlerError)
}

extension DistributableFormat {
    /// No warnings, for the formats that do what the profile asks.
    var warnings: [String] {
        []
    }

    /// No marker, for the formats made inside the output directory.
    func outputMarker(for _: PackageGraph.Product) -> String? {
        nil
    }

    /// Checks nothing, for the formats that need no checks of their own.
    func checkBeforeBuilding(toolbox _: Toolbox, version _: AppVersion) throws(BundlerError) {
    }

    /// A path of the profile, made absolute against the configuration file's directory.
    func resolve(_ path: String) -> String {
        Paths.absolute(path, from: configurationDirectory)
    }
}

// MARK: - Shared steps

extension AssemblyContext {
    /// Copies the resource bundles of the product into a directory, where `Bundle.module` finds them, without the
    /// `.gitignore` files that SwiftPM's `.copy` brings with a directory of resources.
    ///
    /// - Parameter directory: The directory, which exists.
    /// - Throws: ``BundlerError`` if the build's directory can't be read or a bundle can't be copied.
    func copyResourceBundles(to directory: String) throws(BundlerError) {
        let bundles = try package.resourceBundles(among: FileSystem.contents(of: binDirectory), of: product)
        for bundle in bundles {
            let destination = directory.appendingPathComponent(bundle)
            try FileSystem.copy(binDirectory.appendingPathComponent(bundle), to: destination)
            try FileSystem.removeFiles(named: ".gitignore", in: destination)
            report(.progress("Copied the resource bundle \(bundle)"))
        }
    }

    /// Copies SwiftDuet's licences that the application needs on a platform into a directory, which is created.
    ///
    /// - Parameters:
    ///   - platform: The platform the distributable is for.
    ///   - directory: The directory of the licences.
    ///   - packsWithWrappe: Whether the executable is packed with wrappe, whose runner goes with it.
    /// - Throws: ``BundlerError`` if a licence can't be copied.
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

/// What the Swift toolchain tells of itself.
enum SwiftToolchain {
    /// The directories of the toolchain's Swift libraries, from `swift -print-target-info`, in its order: on Linux,
    /// `lib/swift/linux` first; on Windows, the directories of the DLLs, among them the runtime's own.
    ///
    /// - Parameter swift: The absolute path of `swift`.
    /// - Returns: The absolute paths of the directories.
    /// - Throws: ``BundlerError`` if `swift` fails or its output can't be read.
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
