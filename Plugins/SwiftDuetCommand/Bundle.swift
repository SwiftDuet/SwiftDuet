import Foundation
import PackagePlugin

/// `swift package sd-cli bundle`: builds a product of the package and makes a distributable of it, as a profile of the
/// configuration file says; with `mailbox`, only writes `AppIdentity.swift` into the package's `SDBundlerMailbox`.
///
/// The options are `sd-cli bundle`'s, and relative paths are relative to the package's directory, where the output
/// directory must be, because the plugin can only write there. `sd-cli bundle` builds in `.bundlerBuild`, whose lock
/// isn't the one SwiftPM holds while the plugin runs, and runs SwiftPM without its sandbox, which the plugin's own
/// can't hold.
enum Bundle {
    /// Runs `sd-cli bundle` in the package's directory.
    ///
    /// - Parameters:
    ///   - context: The plugin's context.
    ///   - tool: The executable of `sd-cli`.
    ///   - arguments: The arguments after `bundle`.
    static func perform(context: PluginContext, tool: URL, arguments: [String]) throws {
        let directory = context.package.directoryURL
        var arguments = arguments
        if !arguments.contains(where: { $0.hasSuffix(".swift") }) {
            // After `mailbox`, which must come first to be taken for the subcommand.
            arguments.insert(directory.appending(path: "Package.swift").path, at: arguments.first == "mailbox" ? 1 : 0)
        }
        let process = Process()
        process.executableURL = tool
        process.arguments = ["bundle"] + arguments + ["--in-plugin"]
        process.currentDirectoryURL = directory
        try process.run()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw SwiftDuetCommandError("sd-cli bundle failed")
        }
    }
}
