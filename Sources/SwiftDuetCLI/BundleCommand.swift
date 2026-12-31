import ArgumentParser
import Foundation
import SwiftDuetBundler

// MARK: - BundleCommand

/// `sd-cli bundle`: builds a Swift package product and packages it according to a profile of `Distribute.yaml`, or
/// of several configuration files applied one after the other, with ``MakeCommand``, its default; or, with
/// `sd-cli bundle mailbox`, only writes the package's mailbox.
///
/// A group, because ArgumentParser takes a word after a command with arguments of its own for one of them, and asks
/// for that command's required options even before its subcommands.
struct BundleCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bundle",
        abstract: MakeCommand.configuration.abstract,
        subcommands: [MakeCommand.self, MailboxCommand.self],
        defaultSubcommand: MakeCommand.self
    )
}

// MARK: - MakeCommand

/// `sd-cli bundle`, without a subcommand: builds a Swift package product and packages it according to a profile.
struct MakeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "make",
        abstract: "Builds a SwiftDuet application and packages a distributable according to a profile.",
        discussion: """
        The configuration file defines a dictionary of profiles. Keys specify a profile name optionally followed by \
        inherited profiles in quotes, e.g. "Mac: Base, Release". Parent profiles are merged left to right (merging \
        dictionaries recursively by key) before applying the profile's own keys. Several configuration files apply \
        one after the other: a profile that a later file declares again keeps what the earlier ones give it, and \
        gets the later file's parents and keys over it. A profile with a format (such as \
        MacOSAppBundle) produces a distributable; profiles without one are virtual and only inherited from. \
        The bundler builds the product in .bundlerBuild (separate from normal builds), then copies the executable, \
        resource bundles, icon, and SwiftDuet licenses into the distributable. Required system tools are checked \
        before building. Only the current host platform's distributables can be built until Swift supports \
        cross-compilation; on Windows, those of both x86_64 and ARM64. See \
        https://swiftduet.github.io/CLI-Tools/distribute-yaml/ for profile configuration keys, \
        https://swiftduet.github.io/CLI-Tools/macos/ for signing, notarization, the App Store, disk images and the \
        compliance check on macOS, https://swiftduet.github.io/CLI-Tools/windows/ for signing, MSIX packages and the \
        Microsoft Store on Windows, and https://swiftduet.github.io/CLI-Tools/linux/ for Flatpaks on Linux.
        """
    )

    @Argument(
        help: ArgumentHelp(
            "Paths to Package.swift and the configuration files, the configuration files in the order they apply.",
            discussion: """
            Defaults to Package.swift and Distribute.yaml in the current directory. Relative paths in the profiles are \
            relative to the first configuration file's directory.
            """,
            valueName: "files"
        )
    )
    var files: [String] = []

    @Option(name: [.short, .long], help: "Profile name to build.")
    var profile: String?

    @Option(name: [.short, .long], help: "Output directory for the distributable.")
    var output: String

    @Flag(name: [.short, .long], help: "Overwrite any existing distributable at the output path.")
    var force = false

    @Flag(name: [.short, .long], help: "Remove .bundlerBuild after building the distributable.")
    var clean = false

    @Option(
        name: .customLong("apple-compliance-check"),
        help: ArgumentHelp(
            "Whether to check a macOS bundle against Apple's rules before signing it.",
            discussion: "true or false; no effect on Windows and Linux.",
            valueName: "true|false"
        )
    )
    var appleComplianceCheck = true

    @Flag(help: .hidden)
    var inPlugin = false

    @OptionGroup
    var style: OutputOptions

    /// Builds the distributable, or prints the error and exits with failure.
    func run() throws {
        var options = try Self.options(files: files, profile: profile, output: output)
        options.force = force
        options.cleansUp = clean
        options.runsInPlugin = inPlugin
        options.checksAppleCompliance = appleComplianceCheck
        options.showsToolOutput = !style.json && !style.quiet
        let console = style.console
        if style.json {
            var progress: [String] = []
            var warnings: [String] = []
            let bundler = Bundler(options: options) { message in
                switch message {
                case let .progress(text):
                    if !style.quiet {
                        progress.append(text)
                    }
                case let .warning(text):
                    warnings.append(text)
                }
            }
            do {
                let outputs = try bundler.makeDistributable()
                console.writeJSON(BundleJSON(
                    ok: true,
                    outputs: outputs,
                    warnings: warnings,
                    progress: style.quiet ? nil : progress,
                    error: nil
                ))
            }
            catch {
                console.writeJSON(BundleJSON(
                    ok: false,
                    outputs: nil,
                    warnings: warnings,
                    progress: style.quiet ? nil : progress,
                    error: error.message
                ))
                throw ExitCode.failure
            }
            return
        }
        try Self.run(Self.bundler(options, console: console), console: console) { bundler throws(BundlerError) in
            try bundler.makeDistributable()
        }
    }

    /// The bundler's options for the files given on the command line, a `Package.swift` and configuration files told
    /// apart by their extensions.
    ///
    /// - Parameters:
    ///   - files: The paths given, in any order; `Package.swift` and `Distribute.yaml` when none is of their kind.
    ///   - profile: The profile's name, or `nil`.
    ///   - output: The output directory.
    /// - Returns: The options.
    /// - Throws: `ValidationError` if a file is of neither kind, or if two are `.swift` files.
    static func options(files: [String], profile: String?, output: String) throws -> Bundler.Options {
        var manifest: String?
        var configurations: [String] = []
        for file in files {
            if file.hasSuffix(".swift") {
                guard manifest == nil else {
                    throw ValidationError("give one Package.swift")
                }
                manifest = file
            }
            else if file.hasSuffix(".yaml") || file.hasSuffix(".yml") {
                configurations.append(file)
            }
            else {
                throw ValidationError("\(file) is neither a Package.swift nor a .yaml file")
            }
        }
        return Bundler.Options(
            manifest: manifest ?? "Package.swift",
            configurations: configurations.isEmpty ? ["Distribute.yaml"] : configurations,
            profile: profile,
            output: output
        )
    }

    /// A bundler that prints its progress to standard output and its warnings to standard error via `console`.
    static func bundler(_ options: Bundler.Options, console: ConsoleStyle) -> Bundler {
        Bundler(options: options) { message in
            switch message {
            case let .progress(text):
                console.progress(text)
            case let .warning(text):
                console.warning(text)
            }
        }
    }

    /// Runs `work` with `bundler`, or prints its error via `console` and exits with failure.
    static func run(
        _ bundler: Bundler,
        console: ConsoleStyle,
        _ work: (Bundler) throws(BundlerError) -> some Any
    ) throws {
        do {
            _ = try work(bundler)
        }
        catch {
            console.error(error.message)
            throw ExitCode.failure
        }
    }
}

// MARK: - MailboxCommand

/// `sd-cli bundle mailbox`: writes `AppIdentity.swift` into the package's mailbox target (`SDBundlerMailbox`,
/// `SDBundleMailbox` or `SDMailbox`, the first found) with a profile's values, as `sd-cli bundle` does before building,
/// without building anything.
struct MailboxCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mailbox",
        abstract: "Writes AppIdentity.swift into the package's mailbox target, without building.",
        discussion: """
        Writes the file with the profile's values, as sd-cli bundle does before building, and only when its text \
        changes. The mailbox target is the first of SDBundlerMailbox, SDBundleMailbox and SDMailbox that the package \
        has. The profile may be of any platform. Fails if the package has none of them. See \
        https://swiftduet.github.io/CLI-Tools/bundle/.
        """
    )

    @Argument(
        help: ArgumentHelp(
            "Paths to Package.swift and the configuration files, the configuration files in the order they apply.",
            discussion: "Defaults to Package.swift and Distribute.yaml in the current directory.",
            valueName: "files"
        )
    )
    var files: [String] = []

    @Option(name: [.short, .long], help: "Profile name whose values the file gets.")
    var profile: String?

    @Flag(help: .hidden)
    var inPlugin = false

    @OptionGroup
    var style: OutputOptions

    /// Writes the file, or prints the error and exits with failure.
    func run() throws {
        var options = try MakeCommand.options(files: files, profile: profile, output: ".")
        options.runsInPlugin = inPlugin
        options.showsToolOutput = !style.json && !style.quiet
        let console = style.console
        if style.json {
            var progress: [String] = []
            var warnings: [String] = []
            let bundler = Bundler(options: options) { message in
                switch message {
                case let .progress(text):
                    if !style.quiet {
                        progress.append(text)
                    }
                case let .warning(text):
                    warnings.append(text)
                }
            }
            do {
                try bundler.writeMailbox()
                console.writeJSON(MailboxJSON(
                    ok: true,
                    warnings: warnings,
                    progress: style.quiet ? nil : progress,
                    error: nil
                ))
            }
            catch {
                console.writeJSON(MailboxJSON(
                    ok: false,
                    warnings: warnings,
                    progress: style.quiet ? nil : progress,
                    error: error.message
                ))
                throw ExitCode.failure
            }
            return
        }
        try MakeCommand
            .run(MakeCommand.bundler(options, console: console), console: console) { bundler throws(BundlerError) in
                try bundler.writeMailbox()
            }
    }
}

// MARK: - JSON Payloads

/// JSON result emitted by `sd-cli bundle --json`.
private struct BundleJSON: Encodable {
    /// Whether bundling succeeded.
    let ok: Bool
    /// Absolute paths of the created distributables or archives.
    let outputs: [String]?
    /// Warnings reported during bundling.
    let warnings: [String]
    /// Progress messages (omitted when `--quiet` is passed).
    let progress: [String]?
    /// Error message on failure.
    let error: String?
}

/// JSON result emitted by `sd-cli bundle mailbox --json`.
private struct MailboxJSON: Encodable {
    /// Whether writing the mailbox succeeded.
    let ok: Bool
    /// Warnings reported while resolving the profile or package.
    let warnings: [String]
    /// Progress messages (omitted when `--quiet` is passed).
    let progress: [String]?
    /// Error message on failure.
    let error: String?
}
