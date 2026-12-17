import Foundation
import WindowsLayer

// MARK: - PlatformApplication

/// Windows platform backend for ``Desktop``, driving the main-actor run loop, application menu bar, and termination.
///
/// Native windows and message loops run on ``WindowsThread``, leaving the main thread free to run the main actor.
@MainActor
final class PlatformApplication {
    /// Application display name derived from the executable filename.
    nonisolated static var name: String {
        Bundle.main.executableURL?.deletingPathExtension().lastPathComponent ?? "SwiftDuet"
    }

    /// Exit code set once termination begins, or `nil` while running.
    private var exitStatus: Int32?
    /// Application-wide menu bar, or `nil` if none is set.
    private(set) var menuBar: ResolvedMenuBar?
    /// Window currently displaying the application menu bar (the first attached window; keeps the role across
    /// detach/reattach).
    private weak var menuBarWindow: Window?

    /// Routes asynchronous diagnostics from ``WindowsThread`` to ``SDLogger/swiftDuet``.
    init() {
        WindowsThread.reportProblems { level, message in
            switch level {
            case .debug: SDLogger.swiftDuet.debug(message)
            case .warning: SDLogger.swiftDuet.warning(message)
            }
        }
    }

    /// Registers URL schemes, forwards command-line files and URLs to the delegate (or to an existing first instance
    /// when ``DesktopDelegate/isSingleInstance`` is `true`), signals launch completion, and runs the main loop until
    /// exit.
    ///
    /// Command-line URLs are delivered before ``DesktopDelegate/didFinishLaunching()``, matching macOS.
    func run() -> Never {
        precondition(Thread.isMainThread, "SwiftDuet: Desktop.run() wasn't called on the main thread")
        let urls = LaunchArguments.urls(
            fromArguments: Array(CommandLine.arguments.dropFirst()),
            currentDirectory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        )
        if let identifier = Desktop.shared.singleInstanceID, forwardsToFirstInstance(identifier, opening: urls) {
            WindowsThread.stop()
            exit(EXIT_SUCCESS)
        }
        URLSchemeRegistration.register(Desktop.shared.validURLSchemes)
        if !urls.isEmpty {
            Desktop.shared.delegate?.open(urls: urls)
        }
        Desktop.shared.delegate?.didFinishLaunching()
        while true {
            if let exitStatus {
                WindowsThread.stop()
                exit(exitStatus)
            }
            // RunLoop returns after processing one source/timer iteration so `exitStatus` can be checked.
            _ = RunLoop.main.run(mode: .default, before: .distantFuture)
        }
    }

    /// Claims the first-instance role for `identifier`, or forwards `urls` to the existing first instance. If
    /// single-instance coordination fails, logs a warning and continues independently.
    ///
    /// - Parameters:
    ///   - identifier: Application identifier.
    ///   - urls: Files and URLs passed on the command line.
    /// - Returns: `true` if `urls` were forwarded to an existing instance and this process should exit.
    private func forwardsToFirstInstance(_ identifier: String, opening urls: [URL]) -> Bool {
        do {
            let isFirst = try ApplicationInstances.claim(name: identifier) { message in
                guard let urls = InstanceMessage.decode(message) else {
                    SDLogger.swiftDuet.warning("Another instance of the application sent a message that isn't one")
                    return
                }
                Desktop.shared.anotherInstanceDidLaunch(opening: urls)
            }
            if isFirst {
                return false
            }
            try ApplicationInstances.send(InstanceMessage.encode(urls), toFirstInstanceNamed: identifier)
            return true
        }
        catch {
            SDLogger.swiftDuet.warning(
                "The application's instances can't meet, so this one runs on its own: \(error)"
            )
            return false
        }
    }

    /// No-op: Windows has no Dock.
    func setShowsDockIcon(_ showsDockIcon: Bool) {
    }

    /// Opens `url` in the user's default browser or mail client via the Windows shell.
    func openExternally(_ url: URL) {
        url.absoluteString.withUTF16Text { WLOpenURL($0) }
    }

    /// Updates or removes the application menu bar in the window currently hosting it.
    func setMenuBar(_ bar: ResolvedMenuBar?) {
        menuBar = bar
        menuBarWindow?.native?.showMenuBar()
    }

    /// Makes a window that is being attached the one that shows the application's menu bar, if no other window is
    /// attached. A status item's window neither shows it nor counts.
    func windowWillAttach(_ window: Window) {
        guard window.statusItem == nil else {
            return
        }
        if !Desktop.shared.windows.contains(where: { $0 !== window && $0.isAttached && $0.statusItem == nil }) {
            menuBarWindow = window
        }
    }

    /// Returns whether `window` hosts the application menu bar when it does not define its own.
    func showsMenuBar(in window: Window) -> Bool {
        menuBarWindow === window
    }

    /// Presents a fatal error alert (optionally offering to open `help`) and terminates with `EXIT_FAILURE` without
    /// consulting the delegate or windows.
    func fail(_ problem: String, help: URL?) {
        let completion = Completion<Bool> { [self] isAccepted in
            if isAccepted, let help {
                openExternally(help)
            }
            terminate(status: EXIT_FAILURE)
        }
        let memory = LayerMemory()
        withExtendedLifetime(memory) {
            WLShowError(
                memory.text(problem),
                memory.text(Self.name),
                help != nil,
                finishErrorMessage,
                completion.context
            )
        }
    }

    /// Begins application shutdown (after windows and the delegate have approved) with `status`.
    func terminate(status: Int32 = EXIT_SUCCESS) {
        guard exitStatus == nil else {
            return
        }
        exitStatus = status
        Desktop.shared.delegate?.willTerminate()
        // Cancel open dialogs so their blocking modal loops on the windows thread can exit.
        Desktop.shared.dialogs.cancel()
        for window in Desktop.shared.windows {
            window.dialogs.cancel()
        }
    }
}

/// C callback completing `WLShowError`.
private func finishErrorMessage(_ context: UnsafeMutableRawPointer, _ isAccepted: Bool) {
    Completion<Bool>.finish(context, with: isAccepted)
}
