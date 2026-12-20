import Foundation
import PackagePlugin

/// The command plugin of `sd-cli`: runs one of its subcommands on the package.
///
/// ```text
/// swift package --allow-writing-to-package-directory sd-cli <subcommand> <options>
///
/// sd-cli generate [--target <name>]... [-e ts|js] [-r <dir>] [-w]
/// sd-cli cassette [pack] [--target <name>]... [--mime <ext>=<type>]...
/// sd-cli bundle [Distribute.yaml...] -p <profile> -o <dir> [-f] [-c]
/// sd-cli bundle mailbox [Distribute.yaml...] -p <profile>
/// ```
///
/// `generate` writes the code of the package's `@Exposed` windows where their paths say, `cassette` packs each
/// directory of the package's cassette targets, and `bundle` makes a distributable as a profile says, or with
/// `mailbox` only writes the package's `AppIdentity.swift`.
@main
struct SwiftDuetCommand: CommandPlugin {
    /// Runs the subcommand that the first argument names, with the others.
    func performCommand(context: PluginContext, arguments: [String]) async throws {
        guard let subcommand = arguments.first else {
            throw SwiftDuetCommandError("give a subcommand: \(Self.usage)")
        }
        let tool = try context.tool(named: "sd-cli").url
        let options = Array(arguments.dropFirst())
        switch subcommand {
        case "generate":
            try await Generate.perform(context: context, tool: tool, arguments: options)
        case "cassette":
            try Cassette.perform(context: context, tool: tool, arguments: options)
        case "bundle":
            try Bundle.perform(context: context, tool: tool, arguments: options)
        default:
            throw SwiftDuetCommandError("\(subcommand) isn't a subcommand: \(Self.usage)")
        }
    }

    /// The subcommands, as the errors list them.
    private static let usage = "generate, cassette or bundle"
}

extension Process {
    /// Starts `sd-cli`, at `tool`, with `arguments`, in `directory` if it's given.
    static func start(_ tool: URL, _ arguments: [String], in directory: URL? = nil) throws -> Process {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        if let directory {
            process.currentDirectoryURL = directory
        }
        try process.run()
        return process
    }

    /// Waits for the process to end, and returns whether it succeeded.
    func waitForSuccess() -> Bool {
        waitUntilExit()
        return terminationReason == .exit && terminationStatus == 0
    }
}

/// An error that stops the command, with its message.
struct SwiftDuetCommandError: Error, CustomStringConvertible {
    /// The message.
    let description: String

    /// Creates an error with a message.
    init(_ description: String) {
        self.description = description
    }
}
