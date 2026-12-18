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
/// let app = try bundler.makeDistributable()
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
    /// - Returns: Absolute path to the created distributable or archive.
    /// - Throws: ``BundlerError`` on the first encountered error.
    @discardableResult
    public func makeDistributable() throws(BundlerError) -> String {
        let output = options.output
        let profile = try loadProfile()
        let format = try format(of: profile)
        let archive = format.archive
        let container = format.containerFileName
        for warning in format.warnings + profile.buildWarnings
            + (archive?.fileNameWarning(profile: profile.name).map { [$0] } ?? []) {
            report(.warning(warning))
        }
        if !options.checksAppleCompliance, profile.format.key == .macOSAppBundle {
            report(.warning("--apple-compliance-check false: the bundle isn't checked against Apple's rules"))
        }

        let destination = format.destination(in: output)
        let isMadeInOutput = destination == output
        if let file = archive?.fileName ?? container {
            let path = output.appendingPathComponent(file)
            if FileSystem.exists(path), !options.force {
                throw BundlerError("\(path) already exists: remove it, or replace it with --force")
            }
        }
        else if !isMadeInOutput, FileSystem.exists(destination), !options.force {
            throw BundlerError("\(destination) already exists: remove it, or replace it with --force")
        }
        for (key, path) in format.namedFiles where !FileSystem.exists(format.resolve(path)) {
            throw BundlerError("\(profile.name).\(key) names \(format.resolve(path)), which doesn't exist")
        }
        try Licences.checkNoClash(
            Licences.copiedFiles(of: profile.licences.copy.map(format.resolve)),
            key: "\(profile.name).Licenses.Copy"
        )

        let toolbox = try Toolbox(
            finding: [Tool.swift] + format.requiredTools + profile.requiredBuildTools + (archive?.requiredTools ?? [])
        )
        let version = try AppVersion(profile.version)
        try format.checkBeforeBuilding(toolbox: toolbox, version: version)

        let swift = toolbox.path(of: .swift)
        try seedScratchDirectory()
        let package = try PackageGraph.load(
            directory: packageDirectory,
            swift: swift,
            extraArguments: swiftPMArguments,
            traitArguments: profile.traits.arguments
        )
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
        if archive == nil, let marker = format.outputMarker(for: product),
           FileSystem.exists(output.appendingPathComponent(marker)), !options.force {
            throw BundlerError("\(output) already holds a distributable: replace it with --force")
        }
        try Mailbox.deliver(
            to: package,
            product: product,
            directory: packageDirectory,
            profile: profile,
            version: version,
            report: report
        )
        let binDirectory = try build(product, of: package, profile: profile, format: format, swift: swift)

        if archive == nil, container == nil, !isMadeInOutput, FileSystem.exists(destination) {
            try FileSystem.remove(destination)
        }
        try FileSystem.createDirectory(output)
        let temporaryDirectory = try FileSystem.temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: temporaryDirectory) }
        let context = AssemblyContext(
            package: package,
            product: product,
            binDirectory: binDirectory,
            version: version,
            toolbox: toolbox,
            temporaryDirectory: temporaryDirectory,
            outputDirectory: output,
            sandboxArguments: sandboxArguments,
            report: report
        )
        /// Assembles the distributable into `folder`, or, with a container, assembles it apart and puts the container
        /// into `folder`.
        func make(into folder: String) throws(BundlerError) {
            guard let container else {
                try format.assemble(context, at: format.destination(in: folder))
                return
            }
            let staging = temporaryDirectory.appendingPathComponent("Distributable")
            let distributable = format.destination(in: staging)
            try FileSystem.createDirectory(staging)
            try format.assemble(context, at: distributable)
            try FileSystem.createDirectory(folder)
            try format.makeContainer(of: distributable, at: folder.appendingPathComponent(container), context: context)
        }

        let made: String
        if let archive {
            made = try archive.make(
                in: output,
                subject: container,
                toolbox: toolbox,
                report: report,
                assemble: make
            )
        }
        else if let container {
            let staging = temporaryDirectory.appendingPathComponent("Container")
            try make(into: staging)
            made = output.appendingPathComponent(container)
            try FileSystem.copy(staging.appendingPathComponent(container), to: made)
        }
        else {
            try format.assemble(context, at: destination)
            made = destination
        }
        report(.progress("Made \(made), version \(version.text)"))
        if options.cleansUp {
            removeScratchDirectory()
        }
        return made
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
        let swift = try Toolbox(finding: [Tool.swift]).path(of: .swift)
        try seedScratchDirectory()
        let package = try PackageGraph.load(
            directory: packageDirectory,
            swift: swift,
            extraArguments: swiftPMArguments,
            traitArguments: profile.traits.arguments
        )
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
