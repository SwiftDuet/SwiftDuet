import ArgumentParser
import Foundation
import SwiftDuetBundler
import SwiftDuetVersion

// MARK: - SwiftDuetBundlerCommand

/// `sdbundler`: builds a product of a package and makes a distributable of it, as a profile of `Distribute.yaml` says.
@main
struct SwiftDuetBundlerCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sdbundler",
        abstract: "Builds a SwiftDuet application and makes a distributable of it, as a profile says.",
        discussion: """
        The configuration file is a dictionary of profiles. A profile's key is its name, or its name and the \
        profiles it inherits from, in quotes: "Mac: Base, Release". The parents' values are merged from left to \
        right, dictionaries key by key, and the profile's own go over them. A profile with a format, such as \
        MacOSAppBundle, makes a distributable; one without is virtual, and is only inherited from. \
        sdbundler builds the product with swift build, in .bundlerBuild, apart from the build of every day, then \
        puts it, its resource bundles, its icon and SwiftDuet's licences into the distributable. It uses the tools of the system, and checks them all before building. \
        It makes the distributables of the platform it runs on only, until Swift cross-compiles. \
        Documentation/BundlerManual.md describes the profiles' keys.
        """,
        version: swiftDuetVersion
    )

    @Argument(
        help: ArgumentHelp(
            "The package's Package.swift, and the configuration file, in either order.",
            discussion: "The defaults are Package.swift and Distribute.yaml, in the current directory.",
            valueName: "files"
        )
    )
    var files: [String] = []

    @Option(name: [.short, .long], help: "The profile to make.")
    var profile: String?

    @Option(name: [.short, .long], help: "The directory the distributable goes into.")
    var output: String

    @Flag(name: [.short, .long], help: "Replaces the distributable if it's already there.")
    var force = false

    @Flag(name: [.short, .long], help: "Removes .bundlerBuild once the distributable is made.")
    var clean = false

    @Flag(help: .hidden)
    var inPlugin = false

    /// Makes the distributable, or prints the error and fails.
    func run() throws {
        var manifest: String?
        var configuration: String?
        for file in files {
            if file.hasSuffix(".swift") {
                guard manifest == nil else {
                    throw ValidationError("give one Package.swift")
                }
                manifest = file
            }
            else if file.hasSuffix(".yaml") || file.hasSuffix(".yml") {
                guard configuration == nil else {
                    throw ValidationError("give one configuration file")
                }
                configuration = file
            }
            else {
                throw ValidationError("\(file) is neither a Package.swift nor a .yaml file")
            }
        }
        var options = Bundler.Options(
            manifest: manifest ?? "Package.swift",
            configuration: configuration ?? "Distribute.yaml",
            profile: profile,
            output: output
        )
        options.force = force
        options.cleansUp = clean
        options.runsInPlugin = inPlugin
        let bundler = Bundler(options: options) { message in
            switch message {
            case let .progress(text):
                // Unbuffered, so that it comes in order with the output of swift build.
                FileHandle.standardOutput.write(Data((text + "\n").utf8))
            case let .warning(text):
                FileHandle.standardError.write(Data("sdbundler: warning: \(text)\n".utf8))
            }
        }
        do {
            try bundler.makeDistributable()
        }
        catch let error as BundlerError {
            FileHandle.standardError.write(Data("sdbundler: \(error.message)\n".utf8))
            throw ExitCode.failure
        }
    }
}
