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

    /// Starts GTK's thread, which initialises GTK, so windows can be created before ``run()``.
    init() {
        GTKThread.start()
    }

    /// Asks to terminate when the process gets `SIGTERM`, gives the delegate the files and URLs of the command line,
    /// tells it that launching finished, and runs the main actor until the process exits.
    ///
    /// The files and URLs come before ``DesktopDelegate/didFinishLaunching()``, as on macOS.
    func run() -> Never {
        precondition(Thread.isMainThread, "SwiftDuet: Desktop.run() wasn't called on the main thread")
        handleTerminationSignal()
        let urls = Self.urls(
            fromArguments: Array(CommandLine.arguments.dropFirst()),
            currentDirectory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        )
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

    /// The files and URLs that the arguments of the command line name, as a desktop's launcher passes them: each
    /// argument that starts with a scheme and `://`, such as `https://` or `file://`, is a URL, and each other is the
    /// path of a file, relative to the current directory. Arguments that start with `-` are options, and are left out,
    /// except after `--`.
    ///
    /// - Parameters:
    ///   - arguments: The arguments, without the executable's path.
    ///   - currentDirectory: The directory that relative paths start from.
    /// - Returns: The files and URLs, in order.
    nonisolated static func urls(fromArguments arguments: [String], currentDirectory: URL) -> [URL] {
        var urls: [URL] = []
        var areOptionsOver = false
        for argument in arguments where !argument.isEmpty {
            if !areOptionsOver, argument == "--" {
                areOptionsOver = true
                continue
            }
            if !areOptionsOver, argument.hasPrefix("-") {
                continue
            }
            if let url = URL(string: argument), let scheme = url.scheme,
               argument.dropFirst(scheme.count).hasPrefix("://") {
                urls.append(url)
            }
            else {
                urls.append(URL(fileURLWithPath: argument, relativeTo: currentDirectory).standardizedFileURL)
            }
        }
        return urls
    }

    /// Does nothing: Linux has no Dock.
    func setShowsDockIcon(_ showsDockIcon: Bool) {
    }

    /// Changes the application's menu bar, or takes it away for `nil`, in the window that shows it.
    func setMenuBar(_ bar: ResolvedMenuBar?) {
        menuBar = bar
        menuBarWindow?.native?.showMenuBar()
    }

    /// Makes a window that is being attached the one that shows the application's menu bar, if no other window is
    /// attached.
    func windowWillAttach(_ window: Window) {
        if !Desktop.shared.windows.contains(where: { $0 !== window && $0.isAttached }) {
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
