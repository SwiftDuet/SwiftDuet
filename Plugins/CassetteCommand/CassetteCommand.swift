import Foundation
import PackagePlugin

/// The command plugin of `sdcassette`: packs each directory of the package's cassette targets into a cassette, with the
/// C file that embeds it, beside it.
///
/// ```text
/// swift package --allow-writing-to-package-directory sdcassette [--target <name>]... [--mime <ext>=<type>]...
/// ```
///
/// A cassette target is a C target that holds cassettes. Without `--target`, they're the C targets that depend on the
/// `Cassette` product. In each, every directory at the top, except `include`, becomes a cassette named after it:
/// `Main` gives `Main.cassette` and `Main.cassette.c`. A target without an `include` directory, which SwiftPM needs,
/// gets one with an empty header. The other options go to `sdcassette pack`.
///
/// SwiftPM leaves out a C target that has no C file yet, so the first time, name it with `--target`: a name that isn't
/// one of the package's targets is taken as the directory `Sources/<name>`.
@main
struct CassetteCommand: CommandPlugin {
    /// Packs the directories of the chosen targets.
    func performCommand(context: PluginContext, arguments: [String]) async throws {
        var extractor = ArgumentExtractor(arguments)
        let targetNames = extractor.extractOption(named: "target")
        let options = extractor.remainingArguments
        let targets: [(name: String, directory: URL)] = if targetNames.isEmpty {
            context.package.targets.compactMap { $0 as? ClangSourceModuleTarget }.filter(\.usesCassettes)
                .map { ($0.name, $0.directoryURL) }
        }
        else {
            try targetNames.map { name in
                guard let target = context.package.targets.first(where: { $0.name == name }) else {
                    // SwiftPM leaves out a C target without C files, as a target is before it's first packed.
                    let directory = context.package.directoryURL.appending(
                        path: "Sources/\(name)",
                        directoryHint: .isDirectory
                    )
                    guard FileManager.default.fileExists(atPath: directory.path) else {
                        throw CassetteCommandError(
                            "the package has no target \(name), and no directory Sources/\(name)"
                        )
                    }
                    return (name, directory)
                }
                guard let target = target as? ClangSourceModuleTarget else {
                    throw CassetteCommandError("\(name) isn't a C target, which a cassette needs")
                }
                return (target.name, target.directoryURL)
            }
        }
        guard !targets.isEmpty else {
            Diagnostics.warning("""
            No C target depends on the Cassette product: add the dependency, or name the target with --target. \
            A C target without C files, as it is before it's first packed, must be named with --target.
            """)
            return
        }

        let tool = try context.tool(named: "sdcassette").url
        let fileManager = FileManager.default
        for target in targets {
            let root = target.directory
            let include = root.appending(path: "include", directoryHint: .isDirectory)
            if !fileManager.fileExists(atPath: include.path) {
                try fileManager.createDirectory(at: include, withIntermediateDirectories: true)
                let header = "// SwiftPM needs this directory in a C target; the cassettes need no headers.\n"
                try header.write(to: include.appending(path: "\(target.name).h"), atomically: true, encoding: .utf8)
            }
            let directories = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                .filter { item in
                    var isDirectory: ObjCBool = false
                    return !item.lastPathComponent.hasPrefix(".") && item.lastPathComponent != "include"
                        && fileManager.fileExists(atPath: item.path, isDirectory: &isDirectory) && isDirectory.boolValue
                }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            if directories.isEmpty {
                Diagnostics.warning("\(target.name) has no directory to pack")
            }
            for directory in directories {
                let cassette = root.appending(path: directory.lastPathComponent + ".cassette")
                let process = Process()
                process.executableURL = tool
                process.arguments = ["pack", directory.path, "--output", cassette.path, "--c-source"] + options
                try process.run()
                process.waitUntilExit()
                guard process.terminationReason == .exit, process.terminationStatus == 0 else {
                    throw CassetteCommandError("sdcassette couldn't pack \(directory.path)")
                }
            }
        }
    }
}

private extension ClangSourceModuleTarget {
    /// Whether the target depends on the `Cassette` product, which makes it a cassette target.
    var usesCassettes: Bool {
        dependencies.contains { dependency in
            switch dependency {
            case let .product(product):
                product.name == "Cassette"
            default:
                false
            }
        }
    }
}

/// An error that stops the command, with its message.
struct CassetteCommandError: Error, CustomStringConvertible {
    /// The message.
    let description: String

    /// Creates an error with a message.
    init(_ description: String) {
        self.description = description
    }
}
