import Foundation

// MARK: - PlatformApplication

/// Linux implementation of ``Desktop`` managing the main run loop, application menu bar, and process termination.
///
/// GTK windows and webviews run on the dedicated ``GTKThread``, leaving the main thread exclusively for `@MainActor`.
@MainActor
final class PlatformApplication {
    /// The application name derived from its executable filename.
    nonisolated static var name: String {
        Bundle.main.executableURL?.lastPathComponent ?? ProcessInfo.processInfo.processName
    }

    /// Exit code requested by ``terminate(status:)``, or `nil` while running.
    private var exitStatus: Int32?
    /// The application-wide menu bar, or `nil` if none is set.
    private(set) var menuBar: ResolvedMenuBar?
    /// First attached window used to host the application menu bar. Retained weakly so detaching and reattaching
    /// restores the menu bar in that window.
    private weak var menuBarWindow: Window?
    /// Dispatch signal source converting `SIGTERM` into a graceful ``Desktop/terminate()`` call.
    private var terminationSignal: DispatchSourceSignal?
    /// Wayland/X11 startup activation token inherited at launch, forwarded to the primary instance in single-instance
    /// mode.
    private let launchActivationToken: String?
    /// Relays URLs opened by secondary instances to the delegate on the primary instance.
    private let instanceRelay = EventRelay<[URL]>()

    /// Starts the GTK thread and initialises GTK early so windows can be created before ``run()``.
    init() {
        // GTK consumes these environment variables during initialisation.
        let environment = ProcessInfo.processInfo.environment
        launchActivationToken = [environment["XDG_ACTIVATION_TOKEN"], environment["DESKTOP_STARTUP_ID"]]
            .compactMap(\.self)
            .first { !$0.isEmpty }
        GTKThread.start()
    }

    /// Installs the `SIGTERM` handler, forwards any command-line files and URLs to the delegate, notifies it that
    /// launching completed, and runs the main run loop until the process terminates.
    ///
    /// Command-line URLs are delivered before ``DesktopDelegate/didFinishLaunching()``, matching macOS. When
    /// ``DesktopDelegate/isSingleInstance`` is enabled, secondary instances forward their URLs to the primary instance
    /// and exit immediately.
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
            // Returns after servicing each main run loop iteration.
            _ = RunLoop.main.run(mode: .default, before: .distantFuture)
        }
    }

    /// Claims single-instance ownership for `identifier`, or forwards `urls` to an already-running primary instance.
    ///
    /// - Parameters:
    ///   - identifier: The unique application identifier.
    ///   - urls: Files and URLs passed on the command line when launching this instance.
    /// - Returns: `true` if `urls` were forwarded to an existing primary instance and this process should exit.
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

    /// Installs a `SIGTERM` handler that initiates graceful termination through the windows and delegate; if any
    /// cancels termination, the application remains running.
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

    /// No-op on Linux because there is no Dock.
    func setShowsDockIcon(_ showsDockIcon: Bool) {
    }

    /// Opens `url` in the user's preferred external application via ``SystemLauncher`` on the GTK thread.
    func openExternally(_ url: URL) {
        GTKThread.post {
            SystemLauncher.open(url, over: nil)
        }
    }

    /// Updates (or removes when `nil`) the application menu bar in the window designated to show it.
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

    /// Whether `window` is the window designated to display the application menu bar (when it lacks its own).
    func showsMenuBar(in window: Window) -> Bool {
        menuBarWindow === window
    }

    /// Terminates the application with `status` after windows and the delegate have approved quitting.
    func terminate(status: Int32 = EXIT_SUCCESS) {
        guard exitStatus == nil else {
            return
        }
        exitStatus = status
        Desktop.shared.delegate?.willTerminate()
        // Save settings after willTerminate() so any final changes made by the delegate are persisted.
        UserSettingsFile.saveAll()
        Desktop.shared.dialogs.cancel()
        for window in Desktop.shared.windows {
            window.dialogs.cancel()
        }
    }
}
