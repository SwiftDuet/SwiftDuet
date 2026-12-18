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
        abstract: "Builds a SwiftDuet application and packages a distributable according to a profile.",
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
        resource bundles, icon, and SwiftDuet licences into the distributable. Required system tools are checked \
        before building. Only the current host platform's distributables can be built until Swift supports \
        cross-compilation. See Documentation/BundlerManual.md for profile configuration keys, and \
        Documentation/BundlerManual-AppleCompliance.md for signing, notarisation, the App Store, disk images and the \
        compliance check on macOS, and Documentation/BundlerManual-MicrosoftCompliance.md for signing on Windows.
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

    /// Builds the distributable, or prints the error and exits with failure.
    func run() throws {
        var options = try Self.options(files: files, profile: profile, output: output)
        options.force = force
        options.cleansUp = clean
        options.runsInPlugin = inPlugin
        options.checksAppleCompliance = appleComplianceCheck
        try Self.run(Self.bundler(options)) { bundler throws(BundlerError) in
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

    /// A bundler that prints its progress to standard output and its warnings to standard error.
    static func bundler(_ options: Bundler.Options) -> Bundler {
        Bundler(options: options) { message in
            switch message {
            case let .progress(text):
                // Unbuffered, so that it comes in order with the output of swift build.
                FileHandle.standardOutput.write(Data((ConsoleStyle.styled(text, for: .output) + "\n").utf8))
            case let .warning(text):
                let line = ConsoleStyle.styled("sd-cli bundle: warning: \(text)", for: .error)
                FileHandle.standardError.write(Data((line + "\n").utf8))
            }
        }
    }

    /// Runs `work` with `bundler`, or prints its error and exits with failure.
    static func run(_ bundler: Bundler, _ work: (Bundler) throws(BundlerError) -> some Any) throws {
        do {
            _ = try work(bundler)
        }
        catch {
            let line = ConsoleStyle.styled("sd-cli bundle: \(error.message)", for: .error)
            FileHandle.standardError.write(Data((line + "\n").utf8))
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
        Documentation/BundlerManual.md, section 8.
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

    /// Writes the file, or prints the error and exits with failure.
    func run() throws {
        var options = try MakeCommand.options(files: files, profile: profile, output: ".")
        options.runsInPlugin = inPlugin
        try MakeCommand.run(MakeCommand.bundler(options)) { bundler throws(BundlerError) in
            try bundler.writeMailbox()
        }
    }
}
