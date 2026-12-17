import Foundation

// MARK: - PlatformApplication

/// The Linux side of ``Desktop``: the main thread's run loop, the application's menu bar, and termination.
///
/// GTK, with the windows and their webviews, is on a thread of its own, ``GTKThread``, so the main one only runs the
/// main actor.
@MainActor
final class PlatformApplication {
    /// The application's name: its executable's.
    nonisolated static var name: String {
        Bundle.main.executableURL?.lastPathComponent ?? ProcessInfo.processInfo.processName
    }

    /// The status with which the process exits, or `nil` while it runs.
    private var exitStatus: Int32?
    /// The application's menu bar, or `nil` if it has none.
    private(set) var menuBar: ResolvedMenuBar?
    /// The window that shows the application's menu bar: the one attached when no other window was. It keeps the menu
    /// bar while it's detached, and shows it again if it's attached again.
    private weak var menuBarWindow: Window?
    /// Turns `SIGTERM` into a request to terminate, while the application runs.
    private var terminationSignal: DispatchSourceSignal?
    /// The token of activation that the process was launched with, on Wayland or X11, if it was given one, which it
    /// gives the first instance if it isn't the first.
    private let launchActivationToken: String?
    /// Passes what later instances open to the delegate, while this one is the first.
    private let instanceRelay = EventRelay<[URL]>()

    /// Starts GTK's thread, which initialises GTK, so windows can be created before ``run()``.
    init() {
        // GTK takes them from the environment as it initialises.
        let environment = ProcessInfo.processInfo.environment
        launchActivationToken = [environment["XDG_ACTIVATION_TOKEN"], environment["DESKTOP_STARTUP_ID"]]
            .compactMap { $0 }
            .first { !$0.isEmpty }
        GTKThread.start()
    }

    /// Asks to terminate when the process gets `SIGTERM`, gives the delegate the files and URLs of the command line,
    /// tells it that launching finished, and runs the main actor until the process exits.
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
            exit(EXIT_SUCCESS)
        }
        handleTerminationSignal()
        if !urls.isEmpty {
            Desktop.shared.delegate?.open(urls: urls)
        }
        Desktop.shared.delegate?.didFinishLaunching()
        while true {
            if let exitStatus {
                exit(exitStatus)
            }
            // It returns after each thing that it does.
            _ = RunLoop.main.run(mode: .default, before: .distantFuture)
        }
    }

    /// Makes this instance the first one of the application, if no other is, so that it receives what later ones are
    /// launched to open, or else gives the first one what this one was launched to open.
    ///
    /// - Parameters:
    ///   - identifier: The application's identifier.
    ///   - urls: The files and URLs that this instance was launched to open.
    /// - Returns: Whether another instance received them, so that this one ends.
    private func forwardsToFirstInstance(_ identifier: String, opening urls: [URL]) -> Bool {
        instanceRelay.handle = { urls in
            Desktop.shared.anotherInstanceDidLaunch(opening: urls)
        }
        let receive = instanceRelay.sink()
        let uris = urls.map(\.absoluteString)
        let token = launchActivationToken
        let claim = GTKThread.sync {
            GTKInstanceChannel.claim(identifier, opening: uris, activationToken: token, receive: receive)
        }
        return claim == .forwarded
    }

    /// Makes `SIGTERM`, which the session sends when it ends, and `kill` by default, a request to terminate, which asks
    /// the windows and the delegate, as quitting does. A request that they refuse leaves the application running.
    private func handleTerminationSignal() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                Desktop.shared.terminate()
            }
        }
        source.activate()
        terminationSignal = source
    }

    /// Does nothing: Linux has no Dock.
    func setShowsDockIcon(_ showsDockIcon: Bool) {
    }

    /// Opens a URL in the application that the user chose for it, through ``SystemLauncher``, on GTK's thread.
    func openExternally(_ url: URL) {
        GTKThread.post {
            SystemLauncher.open(url, over: nil)
        }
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

    /// Terminates the application, whose windows and delegate have already agreed, with the given exit status.
    func terminate(status: Int32 = EXIT_SUCCESS) {
        guard exitStatus == nil else {
            return
        }
        exitStatus = status
        Desktop.shared.delegate?.willTerminate()
        // After the delegate, so that the settings it changes are saved too.
        UserSettingsFile.saveAll()
        Desktop.shared.dialogs.cancel()
        for window in Desktop.shared.windows {
            window.dialogs.cancel()
        }
    }
}
