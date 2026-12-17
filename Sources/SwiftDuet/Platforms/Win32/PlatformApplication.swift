import Foundation
import WindowsLayer

// MARK: - PlatformApplication

/// The Windows side of ``Desktop``: the main thread's run loop, the application's menu bar, and termination.
///
/// The windows, with their messages, are on a thread of their own, so the main one only runs the main actor.
@MainActor
final class PlatformApplication {
    /// The application's name: its executable's.
    nonisolated static var name: String {
        Bundle.main.executableURL?.deletingPathExtension().lastPathComponent ?? "SwiftDuet"
    }

    /// The status with which the process exits, or `nil` while it runs.
    private var exitStatus: Int32?
    /// The application's menu bar, or `nil` if it has none.
    private(set) var menuBar: ResolvedMenuBar?
    /// The window that shows the application's menu bar: the one attached when no other window was. It keeps the menu
    /// bar while it's detached, and shows it again if it's attached again.
    private weak var menuBarWindow: Window?

    /// Sends the problems of the windows' thread to the log.
    init() {
        WindowsThread.reportProblems { level, message in
            switch level {
            case .debug: SDLogger.swiftDuet.debug(message)
            case .warning: SDLogger.swiftDuet.warning(message)
            }
        }
    }

    /// Registers the application's URL schemes, gives the delegate the files and URLs of the command line, tells it
    /// that launching finished, and runs the main actor until the process exits.
    ///
    /// The files and URLs come before ``DesktopDelegate/didFinishLaunching()``, as on macOS. With
    /// ``DesktopDelegate/isSingleInstance``, an instance launched while another runs gives them to the other, and
    /// exits.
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
            // It returns after each thing that it does.
            _ = RunLoop.main.run(mode: .default, before: .distantFuture)
        }
    }

    /// Makes this instance the first one of the application, if no other is, so that it receives what later ones are
    /// launched to open, or else gives the first one what this one was launched to open. If either fails, this instance
    /// runs on its own, with a warning.
    ///
    /// - Parameters:
    ///   - identifier: The application's identifier.
    ///   - urls: The files and URLs that this instance was launched to open.
    /// - Returns: Whether another instance received them, so that this one ends.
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

    /// Does nothing: Windows has no Dock.
    func setShowsDockIcon(_ showsDockIcon: Bool) {
    }

    /// Opens a URL in the application that the user chose for it, through the shell.
    func openExternally(_ url: URL) {
        url.absoluteString.withUTF16Text { WLOpenURL($0) }
    }

    /// Changes the application's menu bar, or takes it away for `nil`, in the window that shows it.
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

    /// Whether a window is the one that shows the application's menu bar, unless it has one of its own.
    func showsMenuBar(in window: Window) -> Bool {
        menuBarWindow === window
    }

    /// Tells the user about a problem that keeps the application from working, offering to open a page that may solve
    /// it, and terminates without asking anyone.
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

    /// Terminates the application, whose windows and delegate have already agreed, with the given exit status.
    func terminate(status: Int32 = EXIT_SUCCESS) {
        guard exitStatus == nil else {
            return
        }
        exitStatus = status
        Desktop.shared.delegate?.willTerminate()
        // A dialog that is open keeps its thread busy.
        Desktop.shared.dialogs.cancel()
        for window in Desktop.shared.windows {
            window.dialogs.cancel()
        }
    }
}

/// Receives the answer to a message about an error.
private func finishErrorMessage(_ context: UnsafeMutableRawPointer, _ isAccepted: Bool) {
    Completion<Bool>.finish(context, with: isAccepted)
}
