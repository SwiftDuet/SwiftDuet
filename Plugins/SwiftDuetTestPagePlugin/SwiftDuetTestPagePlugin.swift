import Foundation
import PackagePlugin

/// Build-tool plugin for test targets using `SwiftDuetTesting`.
///
/// Scans the test target and its local package dependencies for Swift files mentioning `@Exposed`, then runs
/// `sd-cli generate --emit swift` to emit constrained `TestPage` extensions (`<module>TestPages.swift`) directly into
/// the test target. Local dependencies are imported with `@testable import`, and no generated code enters application
/// targets.
@main
struct SwiftDuetTestPagePlugin: BuildToolPlugin {
    /// Returns build commands that generate `TestPage` extensions for `target` and its local package dependencies.
    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        guard let target = target as? SourceModuleTarget else {
            return []
        }
        var modules: [(target: SourceModuleTarget, isTestable: Bool)] = [(target, false)]
        for dependency in target.dependencies {
            if case let .target(dependency) = dependency, let module = dependency as? SourceModuleTarget,
               !modules.contains(where: { $0.target.id == module.id }) {
                modules.append((module, true))
            }
        }

        let output = context.pluginWorkDirectoryURL.appending(path: "Generated")
        var commands: [Command] = []
        for (module, isTestable) in modules {
            let sources = module.sourceFiles(withSuffix: "swift").map(\.url)
            let mentionsExposed = try sources.contains { source in
                try String(contentsOf: source, encoding: .utf8).contains("@Exposed")
            }
            guard mentionsExposed else {
                continue
            }
            try commands.append(.buildCommand(
                displayName: "Generating the TestPage members of the windows of \(module.name)",
                executable: context.tool(named: "sd-cli").url,
                arguments: ["generate", "--emit", "swift", "--module", module.moduleName]
                    + (isTestable ? ["--testable"] : [])
                    + ["--output-directory", output.path]
                    + sources.map(\.path),
                inputFiles: sources,
                outputFiles: [output.appending(path: "\(module.moduleName)TestPages.swift")]
            ))
        }
        return commands
    }
}
