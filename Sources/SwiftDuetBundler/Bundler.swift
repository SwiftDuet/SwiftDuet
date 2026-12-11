import Foundation
import PathWorks

// MARK: - BundlerMessage

/// What sdbundler tells as it works.
public enum BundlerMessage: Equatable, Sendable {
    /// A step done.
    case progress(String)
    /// Something wrong that doesn't stop it, such as an unknown key.
    case warning(String)
}

// MARK: - AssemblyContext

/// What a format needs to assemble its distributable.
struct AssemblyContext {
    /// The package.
    let package: PackageGraph
    /// The product.
    let product: PackageGraph.Product
    /// The directory of the build's products.
    let binDirectory: String
    /// The version, with its macros replaced.
    let version: AppVersion
    /// The tools found.
    let toolbox: Toolbox
    /// A directory for intermediate files, removed afterwards.
    let temporaryDirectory: String
    /// The options that every `swift package` command needs where sdbundler runs: `--disable-sandbox` in the command
    /// plugin's sandbox, or none.
    let sandboxArguments: [String]
    /// Where messages go.
    let report: (BundlerMessage) -> Void

    /// The oldest macOS that the manifest of the SwiftDuet the package depends on declares, such as `13.0`.
    ///
    /// The manifest is read in SwiftDuet's checkout, with a scratch directory in ``temporaryDirectory``.
    ///
    /// - Returns: The version, or `nil` if the package doesn't depend on SwiftDuet or its manifest declares none.
    /// - Throws: ``BundlerError`` if the manifest can't be read.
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

/// Builds a package's product and makes a distributable of it, as a profile of the configuration file says.
///
/// It builds in a scratch directory of its own, `.bundlerBuild`, so that a distributable's build, with its own options,
/// doesn't make the build of every day start again, and the command plugin can build while SwiftPM holds the lock of
/// `.build`.
///
/// ```swift
/// let bundler = Bundler(options: Bundler.Options(
///     manifest: "Package.swift",
///     configuration: "Distribute.yaml",
///     profile: "Mac",
///     output: "Distributables"
/// )) { print($0) }
/// let app = try bundler.makeDistributable()
/// ```
public struct Bundler {
    /// What to make, and how.
    public struct Options: Sendable {
        /// The absolute path of the package's `Package.swift`.
        public var manifest: String
        /// The absolute path of the configuration file, `Distribute.yaml`.
        public var configuration: String
        /// The profile, or `nil` if none was chosen.
        public var profile: String?
        /// The absolute path of the directory the distributable goes into.
        public var output: String
        /// Whether to replace a distributable that's already there.
        public var force = false
        /// Whether to remove `.bundlerBuild` once the distributable is made. A build that fails leaves it, so that the
        /// next try doesn't start again.
        public var cleansUp = false
        /// Whether sdbundler runs inside the command plugin, whose sandbox can't hold SwiftPM's own: SwiftPM's commands
        /// then run without it.
        public var runsInPlugin = false

        /// Creates the options.
        ///
        /// A relative path is taken from the current directory, and the options keep it absolute, with its `.` and
        /// `..` resolved.
        ///
        /// - Parameters:
        ///   - manifest: The path of the package's `Package.swift`.
        ///   - configuration: The path of the configuration file.
        ///   - profile: The profile, or `nil` if none was chosen.
        ///   - output: The path of the directory the distributable goes into.
        public init(manifest: String, configuration: String, profile: String?, output: String) {
            self.manifest = Paths.absolute(manifest)
            self.configuration = Paths.absolute(configuration)
            self.profile = profile
            self.output = Paths.absolute(output)
        }
    }

    /// The options.
    public let options: Options
    /// Where messages go.
    private let report: (BundlerMessage) -> Void

    /// Creates a bundler.
    ///
    /// - Parameters:
    ///   - options: What to make, and how.
    ///   - report: Where the progress and warnings go.
    public init(options: Options, report: @escaping (BundlerMessage) -> Void) {
        self.options = options
        self.report = report
    }

    /// The package's directory.
    private var packageDirectory: String {
        options.manifest.removingLastPathComponent
    }

    /// sdbundler's scratch directory, `.bundlerBuild`.
    private var scratchDirectory: String {
        packageDirectory.appendingPathComponent(".bundlerBuild")
    }

    /// The options of every SwiftPM command: sdbundler's scratch directory, and no sandbox inside the plugin's.
    private var swiftPMArguments: [String] {
        ["--scratch-path", scratchDirectory] + sandboxArguments
    }

    /// The options of every SwiftPM command that the command plugin's sandbox needs: `--disable-sandbox` in it.
    private var sandboxArguments: [String] {
        options.runsInPlugin ? ["--disable-sandbox"] : []
    }

    /// Gives a new scratch directory the dependencies that `.build` already has, so that SwiftPM doesn't fetch them
    /// again, which the command plugin's sandbox wouldn't allow.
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

    /// Reads, resolves and checks the profile.
    ///
    /// - Returns: The profile.
    /// - Throws: ``BundlerError`` if the file can't be read or the profile is wrong.
    public func loadProfile() throws(BundlerError) -> Profile {
        guard FileSystem.exists(options.manifest) else {
            throw BundlerError("\(options.manifest) doesn't exist")
        }
        let text: String
        do {
            text = try String(contentsOf: Paths.url(options.configuration), encoding: .utf8)
        }
        catch {
            throw BundlerError("\(options.configuration) can't be read: \(error.localizedDescription)")
        }
        let document = try ProfileDocument(
            ConfigMapping.parsing(yaml: text, file: options.configuration.lastPathComponent ?? "")
        )
        var warnings: [String] = []
        let profile = try document.profile(named: options.profile, warnings: &warnings)
        for warning in warnings {
            report(.warning(warning))
        }
        guard profile.format.key.platform == .host else {
            throw BundlerError("""
            the profile \(profile.name) makes a \(profile.format.key.rawValue), which can only be made on \
            \(profile.format.key.platform.rawValue), until Swift cross-compiles
            """)
        }
        return profile
    }

    /// The format of a profile.
    private func format(of profile: Profile) throws(BundlerError) -> any DistributableFormat {
        let configurationDirectory = options.configuration.removingLastPathComponent
        switch profile.format {
        case let .macOSAppBundle(options):
            return MacOSAppBundle(profile: profile, options: options, configurationDirectory: configurationDirectory)
        case let .linuxElfFolder(options):
            return LinuxElfFolder(profile: profile, options: options, configurationDirectory: configurationDirectory)
        case let .windowsExeFolder(options):
            return WindowsExeFolder(profile: profile, options: options, configurationDirectory: configurationDirectory)
        }
    }

    /// Builds the product and makes the distributable.
    ///
    /// The tools and the files the profile names are checked before anything is built, and an existing distributable
    /// stops it, unless ``Options/force`` is set. A format made in the output directory itself, such as
    /// `LinuxElfFolder` or `WindowsExeFolder`, writes its files there, replacing those of the same names, and leaves
    /// the others. A format with an archive, such as one with `ZipArchive`, is made in a temporary directory instead,
    /// and the output directory gets only the archive, which replaces one of the same name.
    ///
    /// - Returns: The absolute path of the distributable, or of its archive.
    /// - Throws: ``BundlerError`` at the first thing that goes wrong.
    @discardableResult
    public func makeDistributable() throws(BundlerError) -> String {
        let output = options.output
        let profile = try loadProfile()
        let format = try format(of: profile)
        let archive = format.archive
        for warning in format.warnings + (archive?.fileNameWarning(profile: profile.name).map { [$0] } ?? []) {
            report(.warning(warning))
        }

        let destination = format.destination(in: output)
        let isMadeInOutput = destination == output
        if let archive {
            let path = output.appendingPathComponent(archive.fileName)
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

        var tools = [Tool.swift] + format.requiredTools + (archive?.requiredTools ?? [])
        if AppVersion.usesMacros(profile.version) {
            tools.append(.git)
        }
        let toolbox = try Toolbox(finding: tools)
        let version: AppVersion = if AppVersion.usesMacros(profile.version) {
            try AppVersion(profile.version, git: Git(executable: toolbox.path(of: .git), directory: packageDirectory))
        }
        else {
            try AppVersion(profile.version, git: NoGit())
        }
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

        if archive == nil, !isMadeInOutput, FileSystem.exists(destination) {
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
            sandboxArguments: sandboxArguments,
            report: report
        )
        let made: String
        if let archive {
            made = try archive.make(in: output, toolbox: toolbox, report: report) { folder throws(BundlerError) in
                try format.assemble(context, at: format.destination(in: folder))
            }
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

    /// Removes `.bundlerBuild`. A directory that can't be removed is only a warning: the distributable is made.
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

    /// Builds the product with `swift build`, showing its output, and returns the directory of the build's products.
    ///
    /// The product's resource bundles are removed from that directory first, so that those of targets that no longer
    /// declare resources don't go into the distributable: SwiftPM never removes them, and makes again those that are
    /// still declared.
    private func build(
        _ product: PackageGraph.Product,
        of package: PackageGraph,
        profile: Profile,
        format: any DistributableFormat,
        swift: String
    ) throws(BundlerError) -> String {
        var arguments = ["build", "-c", profile.configuration.rawValue, "--product", product.name]
        arguments += format.buildArguments + swiftPMArguments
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

    /// Removes a product's resource bundles from the build's directory, if it exists.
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

// MARK: - NoGit

/// The repository of a version without macros, which never reads it.
private struct NoGit: GitRepository {
    /// Never called.
    func latestTag() throws(BundlerError) -> String {
        throw BundlerError("git isn't available")
    }

    /// Never called.
    func shortCommitHash() throws(BundlerError) -> String {
        throw BundlerError("git isn't available")
    }
}
