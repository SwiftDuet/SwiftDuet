import AppKit

// MARK: - PlatformApplication

/// The AppKit side of ``Desktop``: the application object, its event loop, the menu bar and termination.
///
/// Each platform provides a `PlatformApplication` with the same interface; ``Desktop`` holds the platform-neutral state
/// and rules.
@MainActor
final class PlatformApplication {
    /// The application's name, as the menus show it: its bundle's, or else its process's.
    nonisolated static var name: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ProcessInfo.processInfo.processName
    }

    /// AppKit's application object, created with this object so windows can be created before ``run()``.
    private let application = NSApplication.shared
    /// Receives AppKit's application events.
    private let adapter = ApplicationAdapter()
    /// Set when ``terminate()`` was called with an approved answer, so AppKit terminates without asking again.
    private var isTerminationApproved = false
    /// The application's menu bar, shown when the main window has none of its own.
    let menuBar = MenuBarRenderer()
    /// The menu bar that is `NSApp.mainMenu`, the application's or a window's.
    private(set) var shownMenuBar: MenuBarRenderer?

    /// Creates the AppKit application object.
    init() {
        adapter.platform = self
    }

    /// Installs the delegate, and runs AppKit's event loop until the process exits.
    func run() -> Never {
        application.delegate = adapter
        application.run()
        exit(EXIT_SUCCESS)
    }

    /// Gives the application an icon in the Dock, with the `.regular` activation policy, or none, with `.accessory`.
    func setShowsDockIcon(_ showsDockIcon: Bool) {
        let policy: NSApplication.ActivationPolicy = showsDockIcon ? .regular : .accessory
        if !application.setActivationPolicy(policy) {
            SDLogger.swiftDuet.warning("macOS refused the activation policy \(policy.rawValue)")
        }
    }

    /// Opens a URL in the application that the user chose for it, through `NSWorkspace`.
    func openExternally(_ url: URL) {
        if !NSWorkspace.shared.open(url) {
            SDLogger.swiftDuet.warning("\(url) could not be opened")
        }
    }

    /// Changes the application's menu bar, or empties it for `nil`.
    func setMenuBar(_ bar: ResolvedMenuBar?) {
        menuBar.update(bar)
        showMenuBar(of: application.mainWindow)
    }

    /// Makes the menu bar at the top of the screen that of the given main window, if it has one, or else the
    /// application's.
    ///
    /// - Parameter mainWindow: The main window, or `nil` if there's none.
    func showMenuBar(of mainWindow: NSWindow?) {
        let renderer = (mainWindow?.delegate as? NativeWindow)?.menuBar ?? menuBar
        if application.mainMenu !== renderer.menu {
            application.mainMenu = renderer.menu
        }
        // AppKit adds the windows to its Window menu, so it's only given another.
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

    /// Chooses the item of the menu bar shown whose shortcut a key event is, before the page receives it, if it's an
    /// item whose shortcut reaches the menu first.
    ///
    /// - Returns: Whether an item was chosen.
    func performShortcutFirst(_ event: NSEvent) -> Bool {
        shownMenuBar?.performShortcutFirst(event) ?? false
    }

    /// Terminates the application, whose windows and delegate have already agreed.
    func terminate() {
        isTerminationApproved = true
        application.terminate(nil)
    }

    /// Answers AppKit's termination requests.
    ///
    /// A request from ``terminate()`` is already approved. Other requests (⌘Q, the Dock, logging out) come from the
    /// event loop, where `.terminateLater` works: ``Desktop`` asks the windows and the delegate, and the answer is sent
    /// back to AppKit later.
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

/// Receives AppKit's application events and passes them on to ``Desktop``'s delegate.
@MainActor
private final class ApplicationAdapter: NSObject, NSApplicationDelegate {
    /// The platform application that answers termination requests.
    weak var platform: PlatformApplication?

    /// Activates the application, unless it has no icon in the Dock, and tells the delegate that launching finished.
    func applicationDidFinishLaunching(_ notification: Notification) {
        if Desktop.shared.showsDockIcon {
            // The user has just launched the application.
            NSApplication.shared.requestActivation(overOtherApplications: true)
        }
        Desktop.shared.delegate?.didFinishLaunching()
    }

    /// Answers AppKit's termination request.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        platform?.shouldTerminate() ?? .terminateNow
    }

    /// Tells the delegate that the application is about to terminate.
    func applicationWillTerminate(_ notification: Notification) {
        Desktop.shared.delegate?.willTerminate()
    }

    /// Asks the delegate what to do when the user clicks the Dock icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        Desktop.shared.delegate?.shouldReopen(hasVisibleWindows: hasVisibleWindows) ?? true
    }

    /// Passes files or URLs to open to the delegate.
    func application(_ application: NSApplication, open urls: [URL]) {
        Desktop.shared.delegate?.open(urls: urls)
    }

    /// Leaves the decision to ``Desktop/terminatesAfterLastWindowClosed``.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Opts in to secure state restoration, as AppKit expects.
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }
}

// MARK: - Activation

extension NSApplication {
    /// Asks the system to activate the application, which it may refuse while another application is active.
    ///
    /// On macOS 14 and later, the system decides, with `activate()`, and usually agrees only when the user has just
    /// interacted with the application. On macOS 12 and 13, the application decides, with
    /// `activate(ignoringOtherApps:)`: it is activated over another application only when `overOtherApplications` says
    /// so, which should be only just after the user launched it, or interacted with it in a way that doesn't activate
    /// it, such as clicking its status item; otherwise, only while no other application is active.
    ///
    /// - Parameter overOtherApplications: Whether, before macOS 14, to activate the application even if another one is
    /// active.
    func requestActivation(overOtherApplications: Bool) {
        if #available(macOS 14, *) {
            activate()
        }
        else {
            activate(ignoringOtherApps: overOtherApplications)
        }
    }
}
