import ArgumentParser
import Foundation
import SwiftDuetVersion

/// `sd-cli`: SwiftDuet's command-line tool for generating typed frontend bindings, packing cassettes, and building
/// distributable bundles.
@main
struct SwiftDuetCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sd-cli",
        abstract: "SwiftDuet's CLI: generates frontend bindings, packs cassettes, and builds distributables.",
        version: swiftDuetVersion,
        subcommands: [GenerateCommand.self, CassetteCommand.self, BundleCommand.self]
    )
}

/// `TextOutputStream` writing to `stderr`.
struct StandardError: TextOutputStream {
    /// Writes `text` to standard error.
    mutating func write(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }
}
