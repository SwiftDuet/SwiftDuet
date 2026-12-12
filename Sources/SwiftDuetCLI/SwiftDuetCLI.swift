import ArgumentParser
import Foundation
import SwiftDuetVersion

/// `sd-cli`: SwiftDuet's tool, which generates the typed frontend code of the windows, packs the files of a page into a
/// cassette and makes the distributables of an application.
@main
struct SwiftDuetCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sd-cli",
        abstract: "SwiftDuet's tool: generates the windows' frontend code, packs cassettes and makes distributables.",
        version: swiftDuetVersion,
        subcommands: [GenerateCommand.self, CassetteCommand.self, BundleCommand.self]
    )
}

/// The process's standard error, as a place to print to.
struct StandardError: TextOutputStream {
    /// Writes `text` to standard error.
    mutating func write(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }
}
