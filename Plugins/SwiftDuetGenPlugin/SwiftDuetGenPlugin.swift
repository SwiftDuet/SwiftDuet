import Foundation
import PackagePlugin

/// The build-tool plugin of `sd-cli generate`: generates, on every build, the JavaScript of the target's `@Exposed`
/// windows, and adds it to the target's resources.
///
/// A build command can only write inside the plugin's work directory, and SwiftPM puts the files it generates at the
/// root of the target's resource bundle. So only the file name of each `@Exposed` path counts, the language is always
/// JavaScript, and the pages that import the generated modules must be at the root of the bundle too, for example with
/// `.process("Web")`. For TypeScript, or to write the files where their paths say, use
/// `swift package sd-cli generate` instead.
@main
struct SwiftDuetGenPlugin: BuildToolPlugin {
    /// The command that generates the JavaScript of `target`'s windows, or none when it has no `@Exposed` path.
    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        guard let target = target as? SourceModuleTarget else {
            return []
        }
        let sources = target.sourceFiles(withSuffix: "swift").map(\.url)
        var names: [String] = []
        for source in sources {
            let text = try String(contentsOf: source, encoding: .utf8)
            for path in ExposedPaths.find(in: text) {
                let name = ExposedPaths.javaScriptFileName(for: path)
                if !names.contains(name) {
                    names.append(name)
                }
            }
        }
        guard !names.isEmpty else {
            return []
        }

        let output = context.pluginWorkDirectoryURL.appending(path: "Generated")
        return try [
            .buildCommand(
                displayName: "Generating the JavaScript of the windows of \(target.name)",
                executable: context.tool(named: "sd-cli").url,
                arguments: ["generate", "--emit", "js", "--output-directory", output.path]
                    + names.flatMap { ["--expected-file", $0] }
                    + sources.map(\.path),
                inputFiles: sources,
                outputFiles: names.map { output.appending(path: $0) }
            ),
        ]
    }
}
