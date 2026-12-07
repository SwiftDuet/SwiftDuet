import Foundation
import PackagePlugin

/// The command plugin of `sdgen`: generates the code of the package's `@Exposed` windows where their paths say, in
/// TypeScript or JavaScript.
///
/// ```text
/// swift package --allow-writing-to-package-directory sdgen [--target <name>]... [-e ts|js] [-r <dir>] [-w]
/// ```
///
/// Without `--target`, it reads every target of the package except the tests. The other options go to
/// `sdgen`; the emit root is the package's directory unless `-r` gives another.
@main
struct SwiftDuetGenCommand: CommandPlugin {
    /// Runs `sdgen` over the chosen targets.
    func performCommand(context: PluginContext, arguments: [String]) async throws {
        var extractor = ArgumentExtractor(arguments)
        let targetNames = extractor.extractOption(named: "target")
        let targets: [Target] = targetNames.isEmpty
            ? context.package.targets.filter { ($0 as? SourceModuleTarget)?.kind != .test }
            : try context.package.targets(named: targetNames)
        let inputs = targets.compactMap { ($0 as? SourceModuleTarget)?.directoryURL.path }

        var options = extractor.remainingArguments
        let givesEmitRoot = options.contains { $0 == "-r" || $0 == "--emit-root" || $0.hasPrefix("--emit-root=") }
        if !givesEmitRoot {
            options += ["--emit-root", context.package.directoryURL.path]
        }

        let process = Process()
        process.executableURL = try context.tool(named: "sdgen").url
        process.arguments = options + inputs
        let parent = ParentProcess()
        try process.run()
        // The generator runs in a process group of its own, so Ctrl+C reaches SwiftPM but not it. With --watch, it
        // would run forever, so it's interrupted when SwiftPM, which started this plugin, is gone.
        while process.isRunning {
            if parent.isGone {
                process.interrupt()
                break
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            Diagnostics.error("sdgen failed")
            return
        }
    }
}
