import Foundation
import PathWorks

// MARK: - BundlerMessage

/// Status and warning messages reported by `sd-cli bundle`.
public enum BundlerMessage: Equatable, Sendable {
    /// A completed build or packaging step.
    case progress(String)
    /// A non-fatal issue, such as an unrecognised configuration key.
    case warning(String)
}

// MARK: - AssemblyContext

/// Build outputs, tools, and package metadata passed to a format while assembling a distributable.
struct AssemblyContext {
    /// Resolved package dependency graph.
    let package: PackageGraph
    /// Target executable product being bundled.
    let product: PackageGraph.Product
    /// Directory containing compiled build products.
    let binDirectory: String
    /// Resolved application version with macro placeholders expanded.
    let version: AppVersion
    /// Discovered external CLI tools.
    let toolbox: Toolbox
    /// Scratch directory for intermediate files (cleaned up afterwards).
    let temporaryDirectory: String
    /// Final output directory receiving the distributable and any separate debug symbols.
    let outputDirectory: String
    /// Arguments required by `swift package` commands (`--disable-sandbox` when running inside the command plugin, or
    /// empty).
    let sandboxArguments: [String]
    /// Progress and warning callback.
    let report: (BundlerMessage) -> Void

    /// Minimum macOS deployment target declared by the package's SwiftDuet dependency (e.g. `13.0`), or `nil` if unused
    /// or undeclared.
    ///
    /// Reads the manifest in SwiftDuet's checkout using a scratch directory inside ``temporaryDirectory``.
    ///
    /// - Returns: Declared minimum macOS version, or `nil`.
    /// - Throws: ``BundlerError`` if dumping SwiftDuet's manifest fails.
    func swiftDuetMinimumMacOSVersion() throws(BundlerError) -> String? {
        guard let swiftDuet = package.swiftDuet else {
            return nil
        }
        return try PackageGraph.declaredMinimumMacOSVersion(
            ofPackageAt: swiftDuet.path,
            swift: toolbox.path(of: .swift),
            extraArguments: ["--scratch-path", temporaryDirectory.appendingPathComponent("SwiftDuetManifest")]
                + sandboxArguments
        )
    }
}

// MARK: - Bundler

/// Builds a Swift package executable product and packages it as configured in a `Distribute.yaml` profile.
///
/// Builds inside a dedicated scratch directory (`.bundlerBuild`) so release bundling flags do not invalidate normal
/// development builds, and so the command plugin can run while SwiftPM holds `.build`'s lock.
///
/// ```swift
/// let bundler = Bundler(options: Bundler.Options(
///     manifest: "Package.swift",
///     configurations: ["Distribute.yaml"],
///     profile: "Mac",
///     output: "Distributables"
/// )) { print($0) }
/// let paths = try bundler.makeDistributable()
/// ```
public struct Bundler {
    /// Bundler input and output configuration.
    public struct Options: Sendable {
        /// Absolute path to the package's `Package.swift`.
        public var manifest: String
        /// Absolute paths to the configuration files, such as `Distribute.yaml`, in the order they apply; relative
        /// paths in the profiles are relative to the first one's directory.
        public var configurations: [String]
        /// Selected profile name, or `nil` to auto-select if unambiguous.
        public var profile: String?
        /// Absolute path to the output directory receiving the distributable or archive.
        public var output: String
        /// Whether to overwrite an existing distributable at the destination.
        public var force = false
        /// Whether to delete `.bundlerBuild` after a successful build (retained on failure for incremental retries).
        public var cleansUp = false
        /// Whether `sd-cli bundle` is running inside a SwiftPM command plugin sandbox (disables nested SwiftPM
        /// sandboxing).
        public var runsInPlugin = false
        /// Whether to check a macOS bundle against Apple's rules before signing it (`--apple-compliance-check`); it has
        /// no effect on other platforms.
        public var checksAppleCompliance = true

        /// Creates bundler options, resolving relative paths against the current working directory.
        ///
        /// - Parameters:
        ///   - manifest: Path to `Package.swift`.
        ///   - configurations: Paths to the YAML configuration files, in the order they apply (see
        ///     ``ProfileDocument/layering(_:)``).
        ///   - profile: Profile name, or `nil`.
        ///   - output: Output directory path.
        public init(manifest: String, configurations: [String], profile: String?, output: String) {
            self.manifest = Paths.absolute(manifest)
            self.configurations = configurations.map { Paths.absolute($0) }
            self.profile = profile
            self.output = Paths.absolute(output)
        }
    }

    /// The options.
    public let options: Options
    /// Progress and warning callback.
    private let report: (BundlerMessage) -> Void

    /// Creates a bundler.
    ///
    /// - Parameters:
    ///   - options: Build and output options.
    ///   - report: Callback receiving progress and warning messages.
    public init(options: Options, report: @escaping (BundlerMessage) -> Void) {
        self.options = options
        self.report = report
    }

    /// Root package directory containing `Package.swift`.
    private var packageDirectory: String {
        options.manifest.removingLastPathComponent
    }

    /// Scratch directory for bundler builds (`.bundlerBuild`).
    private var scratchDirectory: String {
        packageDirectory.appendingPathComponent(".bundlerBuild")
    }

    /// Common SwiftPM flags (isolated scratch path plus `--disable-sandbox` if inside a plugin).
    private var swiftPMArguments: [String] {
        ["--scratch-path", scratchDirectory] + sandboxArguments
    }

    /// `--disable-sandbox` when running inside the SwiftPM command plugin sandbox.
    private var sandboxArguments: [String] {
        options.runsInPlugin ? ["--disable-sandbox"] : []
    }

    /// Copies checked-out dependencies from `.build` into a fresh `.bundlerBuild` so SwiftPM skips network fetches that
    /// fail inside the plugin sandbox.
    private func seedScratchDirectory() throws(BundlerError) {
        let build = packageDirectory.appendingPathComponent(".build")
        let state = "workspace-state.json"
        guard !FileSystem.exists(scratchDirectory.appendingPathComponent(state)),
              FileSystem.exists(build.appendingPathComponent(state)) else {
            return
        }
        try FileSystem.createDirectory(scratchDirectory)
        for item in ["checkouts", "repositories", "artifacts", "prebuilts", state] {
            let source = build.appendingPathComponent(item)
            let destination = scratchDirectory.appendingPathComponent(item)
            if FileSystem.exists(source), !FileSystem.exists(destination) {
                try FileSystem.copy(source, to: destination, keepingPermissions: true)
            }
        }
        report(.progress("Gave .bundlerBuild the dependencies of .build"))
    }

    /// Loads, merges, and validates the selected profile, which must make a distributable of this platform.
    ///
    /// - Returns: Resolved profile.
    /// - Throws: ``BundlerError`` if reading or validating fails, or if the profile's format is another platform's.
    public func loadProfile() throws(BundlerError) -> Profile {
        let profile = try mergedProfile()
        guard profile.format.key.platform == .host else {
            throw BundlerError("""
            the profile \(profile.name) makes a \(profile.format.key.rawValue), which can only be made on \
            \(profile.format.key.platform.rawValue), until Swift cross-compiles
            """)
        }
        return profile
    }

    /// Loads, merges, and validates the selected profile, whatever platform its format is for.
    private func mergedProfile() throws(BundlerError) -> Profile {
        guard FileSystem.exists(options.manifest) else {
            throw BundlerError("\(options.manifest) doesn't exist")
        }
        var documents: [ProfileDocument] = []
        for configuration in options.configurations {
            let text: String
            do {
                text = try String(contentsOf: Paths.url(configuration), encoding: .utf8)
            }
            catch {
                throw BundlerError("\(configuration) can't be read: \(error.localizedDescription)")
            }
            try documents.append(ProfileDocument(
                ConfigMapping.parsing(yaml: text, file: configuration.lastPathComponent ?? "")
            ))
        }
        let document = ProfileDocument.layering(documents)
        var warnings: [String] = []
        let profile = try document.profile(
            named: options.profile,
            warnings: &warnings,
            git: Git(directory: packageDirectory)
        )
        for warning in warnings {
            report(.warning(warning))
        }
        return profile
    }

    /// Returns the ``DistributableFormat`` implementation corresponding to `profile`.
    private func format(of profile: Profile) throws(BundlerError) -> any DistributableFormat {
        let configurationDirectory = options.configurations.first?.removingLastPathComponent ?? packageDirectory
        switch profile.format {
        case let .macOSAppBundle(macOSOptions):
            return MacOSAppBundle(
                profile: profile,
                options: macOSOptions,
                configurationDirectory: configurationDirectory,
                checksAppleCompliance: options.checksAppleCompliance
            )
        case let .linuxElfFolder(options):
            return LinuxElfFolder(profile: profile, options: options, configurationDirectory: configurationDirectory)
        case let .windowsExeFolder(options):
            return WindowsExeFolder(profile: profile, options: options, configurationDirectory: configurationDirectory)
        }
    }

    /// Builds the product and packages the distributable.
    ///
    /// Validates required tools, input files, and destination availability before compiling. Unarchived formats writing
    /// directly into the output directory (such as `LinuxElfFolder` and `WindowsExeFolder`) overwrite conflicting files
    /// there while keeping unrelated files; archived formats assemble into a temporary directory and place only the
    /// final archive in `output`.
    ///
    /// A profile for several architectures of Windows makes a distributable for each, one after the other.
    ///
    /// - Returns: Absolute paths to the created distributables or archives.
    /// - Throws: ``BundlerError`` on the first encountered error.
    @discardableResult
    public func makeDistributable() throws(BundlerError) -> [String] {
        let output = options.output
        let profile = try loadProfile()
        let format = try format(of: profile)
        // A container holds all the parts; without one, each part is a distributable.
        let distributables = format.containerFileName == nil
            ? format.parts.map { PlannedDistributable(format: $0, parts: [$0], output: output) }
            : [PlannedDistributable(format: format, parts: format.parts, output: output)]
        for warning in format.warnings
            + distributables.flatMap({ $0.format.folderWarnings(output: $0.directory) })
            + profile.buildWarnings
            + (format.archive?.fileNameWarning(profile: profile.name).map { [$0] } ?? []) {
            report(.warning(warning))
        }
        if !options.checksAppleCompliance, profile.format.key == .macOSAppBundle {
            report(.warning("--apple-compliance-check false: the bundle isn't checked against Apple's rules"))
        }

        for distributable in distributables {
            let result = distributable.result
            if result != distributable.directory, FileSystem.exists(result), !options.force {
                throw BundlerError("\(result) already exists: remove it, or replace it with --force")
            }
        }
        for (key, path) in format.namedFiles where !FileSystem.exists(format.resolve(path)) {
            throw BundlerError("\(profile.name).\(key) names \(format.resolve(path)), which doesn't exist")
        }
        let (licences, licencesKey) = format.licencesToCopy
        try Licences.checkNoClash(Licences.copiedFiles(of: licences), key: licencesKey)

        let toolbox = try Toolbox(
            finding: [Tool.swift] + format.requiredTools + profile.requiredBuildTools
                + (format.archive?.requiredTools ?? [])
        )
        let version = try AppVersion(profile.version)
        try format.checkBeforeBuilding(toolbox: toolbox, version: version)

        let swift = toolbox.path(of: .swift)
        let package = try loadPackage(for: profile, swift: swift)
        let product = try package.executableProduct(named: profile.product)
        try format.checkPackage(package, product: product)
        for warning in CassetteBuildCheck.warnings(
            package: package,
            product: product,
            packageDirectory: packageDirectory,
            profile: profile
        ) {
            report(.warning(warning))
        }
        for distributable in distributables {
            if distributable.format.archive == nil, let marker = distributable.format.outputMarker(for: product),
               FileSystem.exists(distributable.directory.appendingPathComponent(marker)), !options.force {
                throw BundlerError("\(distributable.directory) already holds a distributable: replace it with --force")
            }
            for name in distributable.format.replacedOutputs where !options.force {
                let path = distributable.directory.appendingPathComponent(name)
                if FileSystem.exists(path) {
                    throw BundlerError("\(path) already exists: remove it, or replace it with --force")
                }
            }
        }
        try Mailbox.deliver(
            to: package,
            product: product,
            directory: packageDirectory,
            profile: profile,
            version: version,
            report: report
        )
        var made: [String] = []
        for distributable in distributables {
            let result = try make(
                distributable,
                product: product,
                of: package,
                profile: profile,
                version: version,
                toolbox: toolbox
            )
            report(.progress("Made \(result), version \(version.text)"))
            made.append(result)
        }
        if options.cleansUp {
            removeScratchDirectory()
        }
        return made
    }

    /// One of the results of ``makeDistributable()``: a folder or bundle, or the archive or container that has it.
    private struct PlannedDistributable {
        /// The format that names it, and that packs it.
        let format: any DistributableFormat
        /// The formats of what it holds, each with a build of its own; only a container holds more than one.
        let parts: [any DistributableFormat]
        /// Absolute path to the output directory.
        let output: String

        /// The directory for the distributable, unless it goes in an archive or container, and for debug symbols.
        var directory: String {
            format.directory(in: output)
        }

        /// Absolute path to what is made.
        var result: String {
            (format.archive?.fileName ?? format.containerFileName).map { output.appendingPathComponent($0) }
                ?? format.destination(in: directory)
        }
    }

    /// Builds the parts of `distributable`, assembles them, and puts them in its container or archive.
    ///
    /// - Parameters:
    ///   - distributable: What to make.
    ///   - product: The product to build.
    ///   - package: The package graph.
    ///   - profile: The profile.
    ///   - version: Expanded application version.
    ///   - toolbox: Resolved CLI tools.
    /// - Returns: Absolute path to what was made.
    /// - Throws: ``BundlerError`` on the first encountered error.
    private func make(
        _ distributable: PlannedDistributable,
        product: PackageGraph.Product,
        of package: PackageGraph,
        profile: Profile,
        version: AppVersion,
        toolbox: Toolbox
    ) throws(BundlerError) -> String {
        let format = distributable.format
        let output = distributable.output
        let archive = format.archive
        let container = format.containerFileName
        let temporaryDirectory = try FileSystem.temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: temporaryDirectory) }

        var builds: [(format: any DistributableFormat, context: AssemblyContext)] = []
        for (index, part) in distributable.parts.enumerated() {
            let binDirectory = try build(
                product,
                of: package,
                profile: profile,
                format: part,
                swift: toolbox.path(of: .swift)
            )
            let work = temporaryDirectory.appendingPathComponent("Build-\(index)")
            try FileSystem.createDirectory(work)
            builds.append((part, AssemblyContext(
                package: package,
                product: product,
                binDirectory: binDirectory,
                version: version,
                toolbox: toolbox,
                temporaryDirectory: work,
                outputDirectory: part.directory(in: output),
                sandboxArguments: sandboxArguments,
                report: report
            )))
        }

        let destination = format.destination(in: distributable.directory)
        if archive == nil, container == nil, destination != distributable.directory, FileSystem.exists(destination) {
            try FileSystem.remove(destination)
        }
        try FileSystem.createDirectory(output)

        /// Assembles the distributable into `folder`, or, with a container, assembles its parts apart and puts the
        /// container into `folder`.
        func make(into folder: String) throws(BundlerError) {
            guard let container else {
                for (part, context) in builds {
                    try part.assemble(context, at: part.destination(in: folder))
                }
                return
            }
            var assembled: [AssembledDistributable] = []
            for (part, context) in builds {
                let staging = context.temporaryDirectory.appendingPathComponent("Distributable")
                let path = part.destination(in: staging)
                try FileSystem.createDirectory(staging)
                try part.assemble(context, at: path)
                assembled.append(AssembledDistributable(path: path, context: context))
            }
            try FileSystem.createDirectory(folder)
            try format.makeContainer(of: assembled, at: folder.appendingPathComponent(container))
        }

        if let archive {
            return try archive.make(
                in: output,
                subject: container,
                toolbox: toolbox,
                report: report,
                assemble: make
            )
        }
        if let container {
            let staging = temporaryDirectory.appendingPathComponent("Container")
            try make(into: staging)
            let made = output.appendingPathComponent(container)
            try FileSystem.copy(staging.appendingPathComponent(container), to: made)
            return made
        }
        try make(into: distributable.directory)
        return destination
    }

    /// Writes `AppIdentity.swift` into the package's mailbox target (`SDBundlerMailbox`, `SDBundleMailbox` or
    /// `SDMailbox`, the first found) with the profile's values, as
    /// ``makeDistributable()`` does before building, without building anything.
    ///
    /// The profile may be of any platform, since nothing is built. The file is written only when its text changes.
    ///
    /// - Throws: ``BundlerError`` if the profile or the package can't be read, if the package has no
    ///   mailbox target, or if writing the file fails.
    public func writeMailbox() throws(BundlerError) {
        let profile = try mergedProfile()
        let version = try AppVersion(profile.version)
        let package = try loadPackage(for: profile, swift: Toolbox(finding: [Tool.swift]).path(of: .swift))
        guard Mailbox.target(in: package) != nil else {
            throw BundlerError("the package has no \(Mailbox.targetNamesText) target")
        }
        try Mailbox.deliver(
            to: package,
            product: package.executableProduct(named: profile.product),
            directory: packageDirectory,
            profile: profile,
            version: version,
            report: report
        )
    }

    /// Loads the package's graph, with the profile's traits, after giving a fresh `.bundlerBuild` the dependencies of
    /// `.build`.
    private func loadPackage(for profile: Profile, swift: String) throws(BundlerError) -> PackageGraph {
        try seedScratchDirectory()
        return try PackageGraph.load(
            directory: packageDirectory,
            swift: swift,
            extraArguments: swiftPMArguments,
            traitArguments: profile.traits.arguments
        )
    }

    /// Removes `.bundlerBuild`. Failure logs a warning without failing the build since the distributable is complete.
    private func removeScratchDirectory() {
        guard FileSystem.exists(scratchDirectory) else {
            return
        }
        do {
            try FileSystem.remove(scratchDirectory)
            report(.progress("Removed .bundlerBuild"))
        }
        catch {
            report(.warning(error.message))
        }
    }

    /// Builds `product` with `swift build` (streaming output) and returns the output binaries directory.
    ///
    /// Clears existing resource bundles from `binDirectory` beforehand so stale bundles from removed targets are not
    /// carried over into the distributable; SwiftPM recreates only active resource bundles.
    private func build(
        _ product: PackageGraph.Product,
        of package: PackageGraph,
        profile: Profile,
        format: any DistributableFormat,
        swift: String
    ) throws(BundlerError) -> String {
        var arguments = ["build", "-c", profile.configuration.rawValue, "--product", product.name]
        arguments += format.buildArguments
        arguments += profile.buildArguments(
            packageDirectory: packageDirectory,
            sourceDirectories: package.rootSourceDirectories(for: product)
        )
        arguments += swiftPMArguments
        arguments += profile.traits.arguments
        arguments += profile.swiftBuildFlags
        let path = try Subprocess.run(swift, arguments + ["--show-bin-path"], in: packageDirectory)
            .trimmingWhitespace()
        let binDirectory = Paths.absolute(path, from: packageDirectory)
        try removeResourceBundles(of: product, of: package, in: binDirectory)
        report(.progress("Building \(product.name): swift \(arguments.joined(separator: " "))"))
        try Subprocess.run(swift, arguments, in: packageDirectory, showsOutput: true)
        return binDirectory
    }

    /// Deletes existing resource bundles for `product` in `binDirectory` if present.
    private func removeResourceBundles(
        of product: PackageGraph.Product,
        of package: PackageGraph,
        in binDirectory: String
    ) throws(BundlerError) {
        guard FileSystem.exists(binDirectory) else {
            return
        }
        for bundle in try package.resourceBundles(among: FileSystem.contents(of: binDirectory), of: product) {
            try FileSystem.remove(binDirectory.appendingPathComponent(bundle))
        }
    }
}
