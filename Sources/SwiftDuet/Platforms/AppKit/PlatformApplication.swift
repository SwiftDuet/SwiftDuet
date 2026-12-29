import AppKit

// MARK: - PlatformApplication

/// AppKit implementation of ``Desktop`` managing `NSApplication`, the event loop, the menu bar, and termination.
///
/// Each platform backend provides the same interface so ``Desktop`` can hold platform-neutral state and rules.
@MainActor
final class PlatformApplication {
    /// Application display name used in menus (from `CFBundleName`, falling back to process name).
    nonisolated static var name: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ProcessInfo.processInfo.processName
    }

    /// Shared AppKit application instance, created when it's first needed, so that ``prewarmWebView()`` can come before
    /// it.
    private lazy var application = NSApplication.shared
    /// AppKit application delegate adapter forwarding lifecycle events to ``Desktop``.
    private let adapter = ApplicationAdapter()
    /// Set by ``terminate()`` after windows and the delegate approve quitting, so AppKit proceeds without re-prompting.
    private var isTerminationApproved = false
    /// Application-wide menu bar displayed when the main window has no window-specific menu bar.
    let menuBar = MenuBarRenderer()
    /// Renderer whose menu is currently installed on `NSApp.mainMenu`.
    private(set) var shownMenuBar: MenuBarRenderer?
    /// Observation of the application's effective appearance, from ``run()`` until the process exits.
    private var appearanceObservation: NSKeyValueObservation?

    /// Creates the platform application wrapper and binds its AppKit delegate adapter.
    init() {
        adapter.platform = self
    }

    /// Makes the webview of the first window and starts its web process, before `NSApplication` is created if nothing
    /// needed it yet, so that WebKit starts while AppKit does.
    func prewarmWebView() {
        WebViewParts.prewarm()
    }

    /// The application's effective appearance, light or dark.
    var appearance: Appearance {
        Self.appearance(of: application.effectiveAppearance)
    }

    /// Installs the AppKit delegate, starts observing the appearance and listening to notifications, and starts the
    /// main
    /// event loop.
    func run() -> Never {
        application.delegate = adapter
        observeAppearance()
        Desktop.shared.notifications.start()
        application.run()
        exit(EXIT_SUCCESS)
    }

    /// Reports the current appearance to ``Desktop``, and each change of the application's effective appearance after
    /// it.
    private func observeAppearance() {
        Desktop.shared.platformAppearanceDidChange(to: appearance)
        appearanceObservation = application.observe(\.effectiveAppearance) { application, _ in
            // AppKit changes the effective appearance on the main thread.
            MainActor.assumeIsolated {
                Desktop.shared.platformAppearanceDidChange(to: Self.appearance(of: application.effectiveAppearance))
            }
        }
    }

    /// Whether `appearance` is light or dark; the high-contrast variants match the nearer of Aqua and Dark Aqua.
    private static func appearance(of appearance: NSAppearance) -> Appearance {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }

    /// Switches between a regular Dock-icon app (`.regular`) and a background/menu-bar accessory app (`.accessory`).
    func setShowsDockIcon(_ showsDockIcon: Bool) {
        let policy: NSApplication.ActivationPolicy = showsDockIcon ? .regular : .accessory
        if !application.setActivationPolicy(policy) {
            SDLogger.swiftDuet.warning("macOS refused the activation policy \(policy.rawValue)")
        }
    }

    /// Opens `url` in the user's preferred external application via `NSWorkspace`.
    func openExternally(_ url: URL) {
        if !NSWorkspace.shared.open(url) {
            SDLogger.swiftDuet.warning("\(url) could not be opened")
        }
    }

    /// Updates (or clears when `nil`) the application-wide menu bar and refreshes the active menu.
    func setMenuBar(_ bar: ResolvedMenuBar?) {
        menuBar.update(bar)
        showMenuBar(of: application.mainWindow)
    }

    /// The application's menu bar, which macOS shows for every window that has none of its own.
    func applicationMenuBar(in window: Window) -> ResolvedMenuBar? {
        menuBar.bar
    }

    /// Activates the menu bar of `mainWindow` if it defines one, otherwise falling back to the application menu bar.
    ///
    /// - Parameter mainWindow: The current main window, or `nil` if none exists.
    func showMenuBar(of mainWindow: NSWindow?) {
        let renderer = (mainWindow?.delegate as? NativeWindow)?.menuBar ?? menuBar
        if application.mainMenu !== renderer.menu {
            application.mainMenu = renderer.menu
        }
        // Only update windowsMenu when it changes so AppKit preserves its managed window list.
        if application.windowsMenu !== renderer.windowsMenu {
            application.windowsMenu = renderer.windowsMenu
        }
        if application.servicesMenu !== renderer.servicesMenu {
            application.servicesMenu = renderer.servicesMenu
        }
        if application.helpMenu !== renderer.helpMenu {
            application.helpMenu = renderer.helpMenu
        }
        shownMenuBar = renderer
    }

    /// Attempts to invoke a menu-first shortcut from the currently displayed menu bar before the web page handles
    /// `event`.
    ///
    /// - Returns: `true` if a menu item handled the shortcut.
    func performShortcutFirst(_ event: NSEvent) -> Bool {
        shownMenuBar?.performShortcutFirst(event) ?? false
    }

    /// Terminates the application immediately after windows and the delegate have approved quitting.
    func terminate() {
        isTerminationApproved = true
        application.terminate(nil)
    }

    /// Handles AppKit termination requests.
    ///
    /// Programmatic calls via ``terminate()`` terminate immediately; user- or system-initiated requests (⌘Q, Dock,
    /// logout) return `.terminateLater` so ``Desktop`` can query windows and the delegate asynchronously.
    fileprivate func shouldTerminate() -> NSApplication.TerminateReply {
        if isTerminationApproved {
            return .terminateNow
        }
        let isAsking = Desktop.shared.askToTerminate { [application] answer in
            application.reply(toApplicationShouldTerminate: answer)
        }
        return isAsking ? .terminateLater : .terminateCancel
    }
}

// MARK: - ApplicationAdapter

/// Bridges `NSApplicationDelegate` callbacks to ``Desktop`` and its delegate.
@MainActor
private final class ApplicationAdapter: NSObject, NSApplicationDelegate {
    /// Owning platform application handling termination approval.
    weak var platform: PlatformApplication?

    /// Activates the application on launch (when a Dock icon is shown) and notifies the delegate.
    func applicationDidFinishLaunching(_ notification: Notification) {
        if Desktop.shared.showsDockIcon {
            // Bring the newly launched app to the front.
            NSApplication.shared.requestActivation(overOtherApplications: true)
        }
        Desktop.shared.delegate?.didFinishLaunching()
        Desktop.shared.notifications.beginDelivering()
        Desktop.shared.hotkeys.start()
    }

    /// Delegates termination approval to ``PlatformApplication/shouldTerminate()``.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        platform?.shouldTerminate() ?? .terminateNow
    }

    /// Notifies the delegate immediately prior to process termination.
    func applicationWillTerminate(_ notification: Notification) {
        Desktop.shared.delegate?.willTerminate()
    }

    /// Queries the delegate when the user clicks the Dock icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        Desktop.shared.delegate?.shouldReopen(hasVisibleWindows: hasVisibleWindows) ?? true
    }

    /// Forwards files or URLs opened via Launch Services to the delegate.
    func application(_ application: NSApplication, open urls: [URL]) {
        Desktop.shared.delegate?.open(urls: urls)
    }

    /// Defers last-window termination decisions to ``Desktop/terminatesAfterLastWindowClosed``.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Opts into AppKit secure state restoration.
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }
}

// MARK: - Activation

extension NSApplication {
    /// Requests application activation, which macOS may deny if another application is active.
    ///
    /// On macOS 14+, the system governs `activate()` cooperatively and typically grants focus only in response to
    /// direct user interaction. On macOS 12–13, `activate(ignoringOtherApps:)` overrides other active apps when
    /// `overOtherApplications` is `true` (appropriate only at launch or upon status-item interaction).
    ///
    /// - Parameter overOtherApplications: On macOS 12–13, whether to activate even if another application is currently
    /// frontmost.
    func requestActivation(overOtherApplications: Bool) {
        if #available(macOS 14, *) {
            activate()
        }
        else {
            activate(ignoringOtherApps: overOtherApplications)
        }
    }
}
