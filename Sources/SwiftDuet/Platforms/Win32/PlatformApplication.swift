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
    /// The application-wide menu bar, and the window that shows it.
    var menuBar = ApplicationMenuBar()

    /// Whether ``run()`` makes a webview before a window needs it.
    private var prewarmsWebView = false

    /// Routes asynchronous diagnostics from ``WindowsThread`` to ``SDLogger/swiftDuet``.
    init() {
        WindowsThread.reportProblems { level, message in
            switch level {
            case .debug: SDLogger.swiftDuet.debug(message)
            case .warning: SDLogger.swiftDuet.warning(message)
            }
        }
    }

    /// Asks ``run()`` to prewarm the first window's webview, once it knows that the process isn't a second instance,
    /// which would start WebView2 for nothing.
    func prewarmWebView() {
        prewarmsWebView = true
    }

    /// The applications' theme in Windows' settings, light or dark.
    var appearance: Appearance {
        appThemeAppearance()
    }

    /// Registers URL schemes and document types (unless the application runs from an MSIX package, whose manifest
    /// declares them), starts observing the appearance, forwards command-line files and URLs to the delegate (or to an
    /// existing first instance when ``DesktopDelegate/isSingleInstance`` is `true`), signals launch completion, and
    /// runs the main loop until exit.
    ///
    /// Command-line URLs are delivered before ``DesktopDelegate/didFinishLaunching()``, matching macOS.
    func run() -> Never {
        precondition(Thread.isMainThread, "SwiftDuet: Desktop.run() wasn't called on the main thread")
        let urls = LaunchArguments.urls
        if let identifier = Desktop.shared.singleInstanceID, forwardsToFirstInstance(identifier, opening: urls) {
            WindowsThread.stop()
            exit(EXIT_SUCCESS)
        }
        if prewarmsWebView {
            WebView2.prewarm()
        }
        if !WLIsPackaged() {
            URLSchemeRegistration.register(Desktop.shared.validURLSchemes)
            if let identifier = Desktop.shared.documentTypesID {
                DocumentTypeRegistration.register(Desktop.shared.documentTypes, applicationID: identifier)
            }
        }
        observeAppearance()
        Desktop.shared.notifications.start()
        if !urls.isEmpty {
            Desktop.shared.delegate?.open(urls: urls)
        }
        Desktop.shared.delegate?.didFinishLaunching()
        Desktop.shared.notifications.beginDelivering()
        Desktop.shared.hotkeys.start()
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

    /// Reports the current appearance to ``Desktop``, and each change of the applications' theme after it. If the
    /// system's announcements can't be received, logs a warning, and ``appearance`` stays readable.
    private func observeAppearance() {
        Desktop.shared.platformAppearanceDidChange(to: appearance)
        do {
            try WindowsError.check(WLObserveAppTheme(announceAppTheme))
        }
        catch {
            SDLogger.swiftDuet.warning("The application won't hear when the system's appearance changes: \(error)")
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
        menuBar.bar = bar
        menuBar.window?.native?.showMenuBar()
    }

    /// The application's menu bar, if `window` is the one that shows it.
    func applicationMenuBar(in window: Window) -> ResolvedMenuBar? {
        menuBar.bar(in: window)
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
        Desktop.shared.cancelDialogs()
    }
}

/// The applications' theme in Windows' settings, read from the registry on any thread.
private func appThemeAppearance() -> Appearance {
    WLIsAppThemeDark() ? .dark : .light
}

/// C callback invoked on the windows thread when the system announces a change of its colours, passing the
/// applications' theme on to the main actor.
private func announceAppTheme() {
    let appearance = appThemeAppearance()
    onMainActor {
        Desktop.shared.platformAppearanceDidChange(to: appearance)
    }
}

/// C callback completing `WLShowError`.
private func finishErrorMessage(_ context: UnsafeMutableRawPointer, _ isAccepted: Bool) {
    Completion<Bool>.finish(context, with: isAccepted)
}
