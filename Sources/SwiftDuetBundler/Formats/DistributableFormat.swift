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
    /// The formats of the distributables to make, each with a build of its own: the format itself, unless the profile
    /// names several architectures and the platform has no executables for more than one.
    var parts: [any DistributableFormat] { get }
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
    /// Returns warnings about the name of the folder that people get, which `output` or the archive gives it.
    ///
    /// - Parameter output: Absolute path of the output directory.
    func folderWarnings(output: String) -> [String]
    /// Optional archive wrapper written to the output directory instead of leaving the raw distributable on disk.
    var archive: Archive? { get }
    /// File name of the disk image or installer package that holds the distributable, which the output directory (or
    /// the archive) gets instead of it, or `nil` when the format puts it in none.
    var containerFileName: String? { get }

    /// Marker file name inside the output directory indicating an existing distributable that requires `--force` to
    /// replace (used by flat folder formats whose ``destination(in:)`` is `output` itself; `nil` for self-contained
    /// formats like app bundles).
    ///
    /// - Parameter product: Executable product being bundled.
    /// - Returns: Marker file name, or `nil`.
    func outputMarker(for product: PackageGraph.Product) -> String?

    /// Names in the distributable's directory of what the format replaces whole, besides the marker, which must not be
    /// there without `--force`: they may be someone else's.
    var replacedOutputs: [String] { get }

    /// Directory for the distributable that goes in no archive, and for its separate debug symbols: `output` itself,
    /// unless the format is one of several ``parts``, whose files would have the same names.
    ///
    /// - Parameter output: Absolute path to the output directory.
    /// - Returns: Absolute path to the directory.
    func directory(in output: String) -> String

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

    /// Checks the package and the product before building, such as the traits of its dependencies.
    ///
    /// - Parameters:
    ///   - package: The package graph.
    ///   - product: The product to build.
    /// - Throws: ``BundlerError`` if the format can't be made from them.
    func checkPackage(_ package: PackageGraph, product: PackageGraph.Product) throws(BundlerError)

    /// Assembles the distributable at `destination`.
    ///
    /// - Parameters:
    ///   - context: Build products and package context.
    ///   - destination: Empty target path for the distributable.
    /// - Throws: ``BundlerError`` if file operations or external tools fail.
    func assemble(_ context: AssemblyContext, at destination: String) throws(BundlerError)

    /// Puts the assembled distributables, one for each of ``parts``, in their container, at `path`, when
    /// ``containerFileName`` isn't `nil`.
    ///
    /// - Parameters:
    ///   - distributables: The assembled distributables, in the order of ``parts``.
    ///   - path: Where to write the container, in a directory that exists.
    /// - Throws: ``BundlerError`` if file operations or external tools fail.
    func makeContainer(of distributables: [AssembledDistributable], at path: String) throws(BundlerError)
}

/// A distributable that ``DistributableFormat/assemble(_:at:)`` has assembled, to go in a container.
struct AssembledDistributable {
    /// Absolute path to the distributable.
    let path: String
    /// The context that it was assembled with.
    let context: AssemblyContext
}

extension DistributableFormat {
    /// One distributable by default, this format's.
    var parts: [any DistributableFormat] {
        [self]
    }

    /// The output directory itself by default.
    func directory(in output: String) -> String {
        output
    }

    /// No warnings by default.
    var warnings: [String] {
        []
    }

    /// No warnings about the folder's name by default.
    func folderWarnings(output _: String) -> [String] {
        []
    }

    /// No container by default.
    var containerFileName: String? {
        nil
    }

    /// Nothing to check in the package by default.
    func checkPackage(_: PackageGraph, product _: PackageGraph.Product) throws(BundlerError) {
    }

    /// Nothing to make without a container.
    func makeContainer(of _: [AssembledDistributable], at _: String) throws(BundlerError) {
    }

    /// No marker file by default (for formats creating a dedicated subdirectory in `output`).
    func outputMarker(for _: PackageGraph.Product) -> String? {
        nil
    }

    /// Nothing replaced whole by default.
    var replacedOutputs: [String] {
        []
    }

    /// No extra pre-build checks by default.
    func checkBeforeBuilding(toolbox _: Toolbox, version _: AppVersion) throws(BundlerError) {
    }

    /// Resolves a profile-relative path against the configuration file's directory.
    func resolve(_ path: String) -> String {
        Paths.absolute(path, from: configurationDirectory)
    }

    /// The profile's `Licenses: Copy`, as input files that must exist before building.
    var licenceFiles: [(key: String, path: String)] {
        profile.licences.copy.map { ("Licenses.Copy", $0) }
    }

    /// The files and directories of the profile's `Licenses: Copy`, resolved, with the key to name them by.
    var licencesToCopy: (items: [String], key: String) {
        (profile.licences.copy.map(resolve), "\(profile.name).Licenses.Copy")
    }

    /// Copies the licences that the profile's `Licenses` chooses into `directory`.
    ///
    /// - Parameters:
    ///   - platform: Target platform.
    ///   - directory: Destination directory for licence files, created if there is something to copy.
    ///   - context: Build products and package context.
    ///   - packsWithWrappe: Whether the executable is packed with `wrappe` (whose licence must then be included).
    /// - Throws: ``BundlerError`` if two files would be written to the same place, or if copying any of them fails.
    func copyLicences(
        for platform: Platform,
        to directory: String,
        context: AssemblyContext,
        packsWithWrappe: Bool = false
    ) throws(BundlerError) {
        let (items, key) = licencesToCopy
        try context.copyLicences(
            for: platform,
            to: directory,
            licences: profile.licences,
            copying: items,
            key: key,
            packsWithWrappe: packsWithWrappe
        )
    }
}

// MARK: - Shared steps

extension AssemblyContext {
    /// Separates or strips the debug symbols of `binaries`, before they're signed or packed.
    ///
    /// - Parameters:
    ///   - binaries: Absolute paths of the binaries.
    ///   - mode: The profile's `Build.DebugSymbols`; `nil` and `embedded` leave the binaries as they are.
    ///   - fileExtension: The extension added to a binary's name for its separate symbols, which go into
    ///     ``outputDirectory``, such as `.dSYM`.
    ///   - option: The option with which `strip` removes the symbols.
    ///   - place: Where the binaries are, for the message, such as `the bundle`.
    ///   - extract: Writes the symbols of a binary, the first path, to the second, before it's stripped.
    ///   - link: Tells a binary, once stripped, where its symbols are. Does nothing by default.
    /// - Throws: ``BundlerError`` if a tool fails.
    func processDebugSymbols(
        of binaries: [String],
        mode: DebugSymbolsMode?,
        fileExtension: String,
        strippingWith option: String,
        in place: String,
        extract: (_ binary: String, _ symbols: String) throws(BundlerError) -> Void,
        link: (_ binary: String, _ symbols: String) throws(BundlerError) -> Void = { _, _ in }
    ) throws(BundlerError) {
        guard let mode, mode != .embedded else {
            return
        }
        let strip = toolbox.path(of: .strip)
        guard mode == .separate else {
            for binary in binaries {
                try Subprocess.run(strip, [option, binary])
            }
            if !binaries.isEmpty {
                report(.progress("Stripped debug symbols from \(place)'s binaries"))
            }
            return
        }
        try FileSystem.createDirectory(outputDirectory)
        var extracted: [String] = []
        for binary in binaries {
            let name = binary.fileName + fileExtension
            let symbols = outputDirectory.appendingPathComponent(name)
            if FileSystem.exists(symbols) {
                try FileSystem.remove(symbols)
            }
            try extract(binary, symbols)
            try Subprocess.run(strip, [option, binary])
            try link(binary, symbols)
            extracted.append(name)
        }
        if !extracted.isEmpty {
            let names = extracted.joined(separator: ", ")
            report(.progress("Extracted debug symbols (\(names)) and stripped binaries"))
        }
    }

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

    /// Copies the licences that `licences` chooses into `directory`: SwiftDuet's for `platform`, and what `items` name.
    ///
    /// A file in `items` is copied under its name, and a directory's contents, subdirectories included, go directly
    /// into
    /// `directory`. `directory` is created only if there is something to copy.
    ///
    /// - Parameters:
    ///   - platform: Target platform.
    ///   - directory: Destination directory for licence files.
    ///   - licences: What the profile's `Licenses` chooses.
    ///   - items: Absolute paths of the files and directories of `Licenses: Copy`, which exist.
    ///   - key: Dot-separated path of `Copy` for diagnostics (such as `Mac.Licenses.Copy`).
    ///   - packsWithWrappe: Whether the executable is packed with `wrappe` (whose licence must then be included).
    /// - Throws: ``BundlerError`` if two files would be written to the same place, or if copying any of them fails.
    func copyLicences(
        for platform: Platform,
        to directory: String,
        licences: LicencesOptions,
        copying items: [String],
        key: String,
        packsWithWrappe: Bool = false
    ) throws(BundlerError) {
        var files: [String] = []
        var source = ""
        if licences.swiftDuetLicences {
            if let swiftDuet = package.swiftDuet {
                source = swiftDuet.path.appendingPathComponents(["Licenses", Licences.directory(for: platform)])
                files = Licences.files(
                    for: platform,
                    usesCassette: package.usesCassette(product),
                    usesSwiftLog: swiftDuet.traits.contains("WithAppleSwiftLog"),
                    usesBundler: package.usesBundler(product),
                    packsWithWrappe: packsWithWrappe
                )
            }
            else {
                report(.warning("the package doesn't depend on SwiftDuet, so there are no licences of it to copy"))
            }
        }
        try Licences.checkNoClash(Licences.copiedFiles(of: items), reserved: files, key: key)
        guard !files.isEmpty || !items.isEmpty else {
            return
        }
        try FileSystem.createDirectory(directory)
        for file in files {
            try FileSystem.copy(source.appendingPathComponent(file), to: directory.appendingPathComponent(file))
        }
        if !files.isEmpty {
            report(.progress("Copied the licences: \(files.joined(separator: ", "))"))
        }
        for item in items {
            if FileSystem.isDirectory(item) {
                for name in try FileSystem.contents(of: item) {
                    try FileSystem.copy(item.appendingPathComponent(name), to: directory.appendingPathComponent(name))
                }
            }
            else {
                try FileSystem.copy(item, to: directory.appendingPathComponent(item.fileName))
            }
            report(.progress("Copied \(item) into the licences"))
        }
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

    /// Path to the merge module in which Swift's installer for Windows keeps the runtime's DLLs for `architecture`: the
    /// installer unpacks only the PC's.
    ///
    /// The toolchain is in `Toolchains/<version>+Asserts/usr/bin`, and the module, beside it, in
    /// `Redistributables/<version>`.
    ///
    /// - Parameters:
    ///   - architecture: The architecture.
    ///   - swift: Absolute path to the toolchain's `swift` executable.
    /// - Returns: Absolute path to the module, which may not exist.
    static func runtimeModule(for architecture: WindowsArchitecture, swift: String) -> String {
        let toolchain = swift.removingLastPathComponent.removingLastPathComponent.removingLastPathComponent
        let version = toolchain.fileName.prefix { $0 != "+" }
        return toolchain.removingLastPathComponent.removingLastPathComponent.appendingPathComponents([
            "Redistributables",
            String(version),
            "rtl.shared.\(architecture.installerName).msm",
        ])
    }
}
