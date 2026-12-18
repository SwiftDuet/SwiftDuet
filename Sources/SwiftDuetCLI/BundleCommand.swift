import ArgumentParser
import Foundation
import SwiftDuetBundler

// MARK: - BundleCommand

/// `sd-cli bundle`: builds a Swift package product and packages it according to a profile of `Distribute.yaml`, or
/// of several configuration files applied one after the other.
struct BundleCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bundle",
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
        var options = Bundler.Options(
            manifest: manifest ?? "Package.swift",
            configurations: configurations.isEmpty ? ["Distribute.yaml"] : configurations,
            profile: profile,
            output: output
        )
        options.force = force
        options.cleansUp = clean
        options.runsInPlugin = inPlugin
        options.checksAppleCompliance = appleComplianceCheck
        let bundler = Bundler(options: options) { message in
            switch message {
            case let .progress(text):
                // Unbuffered, so that it comes in order with the output of swift build.
                FileHandle.standardOutput.write(Data((text + "\n").utf8))
            case let .warning(text):
                FileHandle.standardError.write(Data("sd-cli bundle: warning: \(text)\n".utf8))
            }
        }
        do {
            try bundler.makeDistributable()
        }
        catch {
            FileHandle.standardError.write(Data("sd-cli bundle: \(error.message)\n".utf8))
            throw ExitCode.failure
        }
    }
}
