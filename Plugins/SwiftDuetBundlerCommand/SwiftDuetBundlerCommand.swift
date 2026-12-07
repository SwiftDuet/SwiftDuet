import Foundation
import PackagePlugin

/// The command plugin of `sdbundler`: builds a product of the package and makes a distributable of it, as a profile of
/// the configuration file says.
///
/// ```text
/// swift package --allow-writing-to-package-directory sdbundler [Distribute.yaml] -p <profile> -o <dir> [-f] [-c]
/// ```
///
/// The options are `sdbundler`'s, and relative paths are relative to the package's directory, where the output
/// directory must be, because the plugin can only write there. `sdbundler` builds in `.bundlerBuild`, whose lock isn't
/// the one SwiftPM holds while the plugin runs, and runs SwiftPM without its sandbox, which the plugin's own can't
/// hold.
@main
struct SwiftDuetBundlerCommand: CommandPlugin {
    /// Runs `sdbundler` in the package's directory.
    func performCommand(context: PluginContext, arguments: [String]) async throws {
        let directory = context.package.directoryURL
        var arguments = arguments
        if !arguments.contains(where: { $0.hasSuffix(".swift") }) {
            arguments.insert(directory.appending(path: "Package.swift").path, at: 0)
        }
        let process = Process()
        process.executableURL = try context.tool(named: "sdbundler").url
        process.arguments = arguments + ["--in-plugin"]
        process.currentDirectoryURL = directory
        try process.run()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw BundlerCommandError("sdbundler failed")
        }
    }
}

/// An error that stops the command, with its message.
struct BundlerCommandError: Error, CustomStringConvertible {
    /// The message.
    let description: String

    /// Creates an error with a message.
    init(_ description: String) {
        self.description = description
    }
}
