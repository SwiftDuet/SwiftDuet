import ArgumentParser
import Foundation
import SwiftDuetVersion

/// `sd-cli`: SwiftDuet's command-line tool for generating typed frontend bindings, packing cassettes, and building
/// distributable bundles.
package struct SwiftDuetCLI: ParsableCommand {
    package static let configuration = CommandConfiguration(
        commandName: "sd-cli",
        abstract: "SwiftDuet's CLI: generates frontend bindings, packs cassettes, and builds distributables.",
        version: swiftDuetVersion,
        subcommands: [GenerateCommand.self, CassetteCommand.self, BundleCommand.self]
    )

    /// Creates the root command.
    package init() {
    }
}
