import Foundation

// MARK: - Desktop

/// The application's graphical desktop: the object that runs the event loop and owns the windows.
///
/// There is one `Desktop` per process, ``shared``. It keeps each attached window alive until the window closes, passes
/// application-wide events to its ``delegate``, and shows the application's menu bar, which the delegate gives with
/// ``DesktopDelegate/menuBar``.
///
/// A typical application sets a delegate, attaches its first windows when launching finishes, and runs the event loop:
///
/// ```swift
/// Desktop.shared.delegate = AppDelegate()
/// Desktop.shared.run()
/// ```
///
/// Each window's own events, such as resizing or closing, go directly to the ``Window``, not through `Desktop`.
@MainActor
public final class Desktop {
    /// The application's only desktop.
    public static let shared = Desktop()

    /// The object that responds to the application's events.
    ///
    /// Unlike the usual Cocoa convention, `Desktop` holds its delegate with a strong reference, so you can assign a new
    /// object directly: `Desktop.shared.delegate = AppDelegate()`. Once the application runs, a new delegate's
    /// ``DesktopDelegate/menuBar`` replaces the menu bar.
    public var delegate: any DesktopDelegate? {
        didSet {
            if isRunning {
                updateMenuBar()
            }
        }
    }

    /// The attached windows, in the order they were attached.
    ///
    /// `Desktop` keeps each window alive while it's attached, including hidden windows, and releases it when it
    /// closes.
    public private(set) var windows: [Window] = []

    /// A Boolean value that indicates whether the application terminates after its last window closes.
    ///
    /// The default is `true`. Termination is requested as with ``terminate()``, so the delegate can still cancel it.
    /// Hidden windows count, but tool windows don't: the application terminates when the last of its other windows
    /// closes, and its tool windows close with it, so that the palettes of an application whose documents are all
    /// closed don't keep it running. An application that has only tool windows terminates when the last of them closes.
    /// A ``StatusItem``'s window never counts, nor does closing it terminate the application. On macOS, an application
    /// of documents usually sets it to `false`, and stays open without them, as the system's applications do.
    ///
    /// A tool window is one that the platform treats as such: on macOS, a panel
    /// (``AppKitWindowConfiguration/Kind/panel``); on Windows, a window with
    /// ``Win32WindowConfiguration/ExtendedStyle/toolWindow``. ``WindowConfiguration/tool`` and
    /// ``WindowConfiguration/tool(owner:hud:)`` windows are both.
    public var terminatesAfterLastWindowClosed = true

    /// A Boolean value that indicates whether the application has an icon in the Dock, on macOS.
    ///
    /// The default is `true`. An application that lives in the menu bar, through a ``StatusItem``, usually sets it to
    /// `false` before ``run(prewarmsWebView:)``, so that its icon never appears in the Dock or in the application
    /// switcher, and it doesn't become the active application when it launches. Changed while the application runs, it
    /// shows or hides the icon at once, so an application can have one only while an ordinary window is open:
    ///
    /// ```swift
    /// Desktop.shared.showsDockIcon = true
    /// Desktop.shared.attach(SettingsWindow())
    /// ```
    ///
    /// Without the icon, macOS doesn't show the application's menu bar. Windows and Linux have no Dock, and ignore this
    /// property.
    public var showsDockIcon = true {
        didSet {
            if isRunning, showsDockIcon != oldValue {
                platform.setShowsDockIcon(showsDockIcon)
            }
        }
    }

    /// The texts that SwiftDuet shows by itself: the titles of the standard menu items and menus, and the title and the
    /// buttons of the modal dialogs that don't give their own.
    ///
    /// They start as the platform's, in English. An application that translates its interface gives its own before
    /// ``run(prewarmsWebView:)``:
    ///
    /// ```swift
    /// var texts = StandardTexts()
    /// texts.copy = "&Copiar"
    /// texts.dialogTitle = "Clicker"
    /// Desktop.shared.standardTexts = texts
    /// ```
    ///
    /// The standard items and menus read them when they're created, as when SwiftDuet reads a
    /// ``DesktopDelegate/menuBar``; the modal dialogs read their buttons' when they're created, and their title when
    /// they're presented. So a change reaches the menus when they're read again: after it, call ``updateMenuBar()``,
    /// each window's ``Window/updateMenuBar()`` and each status item's ``StatusItem/update()``. See ``StandardTexts``.
    public var standardTexts: StandardTexts {
        get {
            StandardTexts.inUse
        }
        set {
            StandardTexts.inUse = newValue
        }
    }

    /// The application's identifier, in reverse DNS, such as `org.example.Editor`, or `nil` if the application doesn't
    /// give it.
    ///
    /// SwiftDuet needs it for ``DesktopDelegate/isSingleInstance``: on Windows and Linux, the instances of the
    /// application find each other by it; it names the application's ``secrets`` in the system's store; and it
    /// identifies the application's ``notifications``. Give it before ``run(prewarmsWebView:)``, usually from the
    /// `AppIdentity` that `sd-cli bundle` writes in the package's `SDBundlerMailbox` target, so that it's the
    /// identifier of the profile:
    ///
    /// ```swift
    /// Desktop.shared.applicationID = AppIdentity.appID
    /// Desktop.shared.urlSchemes = AppIdentity.urlSchemes
    /// Desktop.shared.delegate = AppDelegate()
    /// Desktop.shared.run()
    /// ```
    ///
    /// Reverse-DNS style identifier with at least two dot-separated components (ASCII letters, digits, `_`, or `-`, not
    /// starting with a digit, matching D-Bus naming rules). Invalid identifiers trigger a programming error when
    /// ``run(prewarmsWebView:)`` requires one.
    public var applicationID: String?

    /// Custom URL schemes handled by the application (for example, `myapp` for `myapp://callback?code=1234`).
    ///
    /// When the user or another application opens a matching URL, the system launches the app if needed and delivers
    /// the URL to ``DesktopDelegate/open(urls:)``. Each platform discovers supported schemes differently:
    ///
    /// - On macOS: read from `CFBundleURLTypes` in the bundle's `Info.plist`, populated by `sd-cli bundle` from the
    /// profile's `URLSchemes` (this property has no effect on macOS).
    /// - On Linux: read from `x-scheme-handler/<scheme>` in the `.desktop` file generated by `sd-cli bundle` (this
    /// property has no effect on Linux).
    /// - On Windows: ``run(prewarmsWebView:)`` registers each scheme for the current user under
    ///   `HKEY_CURRENT_USER\Software\Classes` pointing to the running executable (updating moved executables and taking
    ///   over schemes previously registered by another app). In an MSIX package, they are read from its manifest,
    ///   populated by `sd-cli bundle`, instead.
    ///
    /// Set this before ``run(prewarmsWebView:)``, typically from the generated `AppIdentity` shown in
    /// ``applicationID``, to stay aligned with your bundle profile. Each scheme must begin with an ASCII letter
    /// followed by ASCII letters, digits, `+`, `-`, or `.`; invalid schemes log a programming error and are skipped.
    /// Defaults to empty.
    ///
    /// Because Windows and Linux deliver URL opens by spawning a new process with the URL on the command line, apps
    /// handling callbacks (such as OAuth redirects) usually enable ``DesktopDelegate/isSingleInstance`` so the URL is
    /// forwarded to the already-running instance.
    public var urlSchemes: [String] = []

    /// Types of the documents that the application opens.
    ///
    /// When the user opens such a document, with a double click for example, the system launches the app if needed and
    /// delivers the file's URL to ``DesktopDelegate/open(urls:)``. Each platform discovers the types differently:
    ///
    /// - On macOS: read from `CFBundleDocumentTypes` in the bundle's `Info.plist`, populated by `sd-cli bundle` from
    /// the profile's `DocumentTypes` (this property has no effect on macOS).
    /// - On Linux: read from the MIME types in the `.desktop` file generated by `sd-cli bundle` (this property has no
    /// effect on Linux).
    /// - On Windows: ``run(prewarmsWebView:)`` registers each type for the current user under
    ///   `HKEY_CURRENT_USER\Software\Classes` pointing to the running executable, which also holds the icon of its
    ///   documents, ``DocumentType/iconID``. The app appears in "Open with", and opens the extensions that no other app
    ///   has; what opens the others is the user's choice. The registration needs a valid ``applicationID``: without it,
    ///   it's a programming error and nothing is registered. In an MSIX package, the types are read from its manifest,
    ///   populated by `sd-cli bundle`, instead.
    ///
    /// Set this before ``run(prewarmsWebView:)``, typically from the generated `AppIdentity`:
    ///
    /// ```swift
    /// Desktop.shared.applicationID = AppIdentity.appID
    /// Desktop.shared.documentTypes = AppIdentity.documentTypes.map(DocumentType.init)
    /// ```
    ///
    /// Windows and Linux open a document by spawning a new process, so apps that open documents in the instance that
    /// already runs, as on macOS, enable ``DesktopDelegate/isSingleInstance``. Defaults to empty.
    public var documentTypes: [DocumentType] = []

    /// The system's current appearance, light or dark.
    ///
    /// It can be read before ``run(prewarmsWebView:)``. When the user changes it while the application runs, SwiftDuet
    /// tells the ``delegate`` with ``DesktopDelegate/didChangeAppearance(to:)`` and then each attached window, in the
    /// order of ``windows``, with ``Window/didChangeAppearance(to:)``:
    ///
    /// ```swift
    /// let isDark = Desktop.shared.appearance == .dark
    /// ```
    ///
    /// See ``Appearance``.
    public var appearance: Appearance {
        platform.appearance
    }

    /// Currently attached status items, in attachment order.
    ///
    /// `Desktop` keeps each item alive and visible while attached; see ``StatusItem``.
    public private(set) var statusItems: [StatusItem] = []

    /// Persistent per-user settings stored in each platform's native location.
    ///
    /// Configure once at startup before reading or writing keys; configuration loads settings saved by previous runs,
    /// and accessing settings beforehand logs a programming error.
    ///
    /// ```swift
    /// Desktop.shared.userSettings = UserSettings(
    ///     appKit: AppKitUserSettingsConfiguration(),
    ///     win32: Win32UserSettingsConfiguration(company: "Example", application: "Clicker"),
    ///     linux: LinuxUserSettingsConfiguration(directory: "clicker")
    /// )
    /// ```
    ///
    /// Read and write settings by key:
    ///
    /// ```swift
    /// Desktop.shared.userSettings["showConfirmDialog"] = false
    /// ```
    public var userSettings = UserSettings.unconfigured()

    /// Encrypted credential storage scoped to ``applicationID`` (Keychain on macOS, Credential Manager on Windows, and
    /// Secret Service on Linux).
    ///
    /// ```swift
    /// try await Desktop.shared.secrets.set(refreshToken, for: "google.refresh-token")
    /// let refreshToken = try await Desktop.shared.secrets.string(for: "google.refresh-token")
    /// ```
    ///
    /// Accessing secrets without a valid ``applicationID`` logs a programming error. See ``Secrets``.
    public let secrets = Secrets(service: { Desktop.shared.applicationID }, store: Secrets.platformStore())

    /// The notifications that the system shows for the application, outside its windows.
    ///
    /// ```swift
    /// try await Desktop.shared.notifications.post(
    ///     UserNotification(title: "Export finished", body: "Holidays.mov is ready.")
    /// )
    /// ```
    ///
    /// The user's clicks arrive at ``DesktopDelegate/didRespond(to:)``. Using it without a valid ``applicationID`` logs
    /// a programming error. See ``UserNotifications``.
    public let notifications = UserNotifications(
        applicationID: { Desktop.shared.applicationID },
        backend: UserNotifications.platformBackend(),
        respond: { Desktop.shared.delegate?.didRespond(to: $0) }
    )

    /// The keyboard shortcuts that the application responds to from anywhere, even while another application has the
    /// focus.
    ///
    /// Set it at any time; each new value replaces the one before. SwiftDuet registers the hotkeys with the system once
    /// ``DesktopDelegate/didFinishLaunching()`` returns:
    ///
    /// ```swift
    /// Desktop.shared.globalHotkeys = [
    ///     Hotkey(
    ///         "show-machine",
    ///         description: "Show the vending machine",
    ///         shortcut: KeyboardShortcut("v", modifiers: [.command, .shift])
    ///     ) { machineWindow.activate() },
    /// ]
    /// ```
    ///
    /// Windows have priority. When the user presses a global hotkey, the window that had the focus last, among the
    /// attached windows with the same shortcut in their ``Window/hotkeys``, responds with its own action, even while
    /// it's hidden or minimised; the action given here runs only if there's no such window. Holding the keys down runs
    /// it once.
    ///
    /// The system may refuse a hotkey, for example because another application has the shortcut:
    /// ``DesktopDelegate/didFailToRegister(_:error:)`` tells which and why. While a global hotkey is registered, the
    /// system takes its keys from every application, so choose shortcuts that others are unlikely to use, with two
    /// modifiers at least:
    ///
    /// - On macOS, no permission is needed. Applications can share a shortcut, and then each of them responds.
    /// - On Windows, F12 is reserved for the debugger.
    /// - On Linux, the desktop's portal registers them, where it has `org.freedesktop.portal.GlobalShortcuts`. The
    /// shortcut is only a suggestion: the desktop usually asks the user, who can choose other keys, and may ask again
    /// when the hotkeys change. Outside a Flatpak, GNOME refuses the hotkeys of an application that it doesn't know:
    /// ``applicationID`` must be the name of an installed `.desktop` file, such as `org.example.Editor` for
    /// `~/.local/share/applications/org.example.Editor.desktop`, which `sd-cli bundle` writes for the profile's
    /// `AppID`.
    ///
    /// See ``Hotkey`` for the rules that hotkeys follow. Defaults to empty.
    public var globalHotkeys: [Hotkey] = [] {
        didSet {
            hotkeys.set(globalHotkeys)
        }
    }

    /// Web process groups that currently have attached windows, ordered by first window attachment.
    ///
    /// A group remains here from when its first window attaches until its last window closes. See ``WebProcessGroup``.
    public var webProcessGroups: [WebProcessGroup] {
        var groups: [WebProcessGroup] = []
        for window in windows {
            if let group = window.webProcessGroup, !groups.contains(where: { $0 === group }) {
                groups.append(group)
            }
        }
        return groups
    }

    /// Registers ``globalHotkeys`` and gives their presses to what responds to them.
    let hotkeys = GlobalHotkeys(
        backend: GlobalHotkeys.platformBackend(),
        windows: { Desktop.shared.windows },
        fail: { Desktop.shared.delegate?.didFailToRegister($0, error: $1) }
    )
    /// Presenter managing standalone file dialogs (one at a time).
    let dialogs = DialogPresenter()
    /// Item ID generator for application menu bar items.
    let menuIdentities = MenuItemIdentities()
    /// Platform-specific application wrapper and run loop.
    let platform = PlatformApplication()
    /// Whether ``run(prewarmsWebView:)`` has been invoked.
    private(set) var isRunning = false
    /// Whether a termination confirmation flow is currently in progress.
    private var isAskingToTerminate = false
    /// Windows currently mid-detachment to break cyclic owner detachment.
    private var windowsBeingDetached: Set<ObjectIdentifier> = []
    /// Re-entrancy guard set while evaluating ``DesktopDelegate/menuBar``.
    private var isReadingMenuBar = false

    /// Creates the shared desktop coordinator and its platform application.
    private init() {
    }

    /// Attaches a window, creating its native window and webview and loading its page.
    ///
    /// The window remains hidden until its page loads, at which point ``Window/didLoad()`` shows it by default.
    /// `Desktop` keeps the window alive until it closes; closed windows can be re-attached later, reloading their page.
    ///
    /// Attaching an already-attached window, or attaching a window before its configured owner (such as a
    /// ``WindowConfiguration/tool(owner:hud:)`` window) is attached, logs a programming error.
    ///
    /// - Parameter window: The window to attach.
    public func attach(_ window: Window) {
        attach(window, group: nil)
    }

    /// Attaches a window whose page shares a web process with the other windows in `group` on platforms that support
    /// process sharing.
    ///
    /// Behaves like ``attach(_:)``, except the webview joins an existing process in `group` (or starts one if `group`
    /// is empty) and stays in it until closed.
    ///
    /// ```swift
    /// let palettes = Desktop.shared.makeWebProcessGroup()
    /// Desktop.shared.attach(ColoursWindow(), in: palettes)
    /// Desktop.shared.attach(BrushesWindow(), in: palettes)
    /// ```
    ///
    /// Pages sharing a process share its execution thread and terminate together if the process exits; see
    /// ``WebProcessGroup`` for platform details.
    ///
    /// - Parameters:
    ///   - window: The window to attach.
    ///   - group: The web process group to join, created via ``makeWebProcessGroup()``.
    public func attach(_ window: Window, in group: WebProcessGroup) {
        attach(window, group: group)
    }

    /// Creates a new ``WebProcessGroup`` for sharing a single web process across multiple windows on supported
    /// platforms.
    ///
    /// Pass the group to ``attach(_:in:)``. No web process starts until its first window attaches, and `Desktop` lists
    /// the group in ``webProcessGroups`` while at least one window remains attached. See ``WebProcessGroup``.
    ///
    /// - Returns: An empty web process group.
    public func makeWebProcessGroup() -> WebProcessGroup {
        .init()
    }

    /// Attaches `window`, optionally joining `group`.
    private func attach(_ window: Window, group: WebProcessGroup?) {
        guard !window.isAttached else {
            programmingError("\(type(of: window)) is already attached")
            return
        }
        if let owner = window.configuration.platformOwner, !owner.isAttached {
            programmingError("\(type(of: window)) was attached while its owner, \(type(of: owner)), is not attached")
        }
        windows.append(window)
        window.webProcessGroup = group
        window.attachNative()
    }

    /// Immediately closes and detaches `window` without consulting ``Window/shouldClose()``.
    ///
    /// Owned windows (such as ``WindowConfiguration/tool(owner:hud:)`` windows) close first, then the native window and
    /// webview are destroyed, ``Window/didClose()`` is called, and `Desktop` releases `window`. If it was the last
    /// non-tool window and ``terminatesAfterLastWindowClosed`` is `true`, application termination is requested. Calling
    /// this on a detached window has no effect.
    ///
    /// Equivalent to calling ``Window/close()``.
    ///
    /// - Parameter window: The window to close.
    public func detach(_ window: Window) {
        let id = ObjectIdentifier(window)
        guard windows.contains(where: { $0 === window }), !windowsBeingDetached.contains(id) else {
            return
        }
        windowsBeingDetached.insert(id)
        for owned in windows where owned !== window && owned.configuration.platformOwner === window {
            detach(owned)
        }
        // Detaching owned windows may shift indices, so re-locate `window` before removing it.
        guard let index = windows.firstIndex(where: { $0 === window }) else {
            windowsBeingDetached.remove(id)
            return
        }
        window.detachNative()
        windows.remove(at: index)
        // Detached by now, so that a didClose() that attaches the window again can close it again.
        windowsBeingDetached.remove(id)
        window.didClose()
        if terminatesAfterLastWindowClosed, Self.isLast(window, remaining: windows) {
            terminate()
        }
    }

    /// Attaches a status item, displaying its icon and menu until detached.
    ///
    /// ``StatusItem/icon``, ``StatusItem/toolTip``, and ``StatusItem/menu`` are read immediately and again whenever
    /// ``StatusItem/update()`` is called. Status items may be attached before ``run(prewarmsWebView:)``, and can be
    /// re-attached after being detached. `Desktop` keeps attached items alive.
    ///
    /// ```swift
    /// func didFinishLaunching() {
    ///     Desktop.shared.attach(SyncStatus())
    /// }
    /// ```
    ///
    /// Attaching an already-attached status item logs a programming error and has no effect.
    ///
    /// - Parameter statusItem: The status item to attach.
    public func attach(_ statusItem: StatusItem) {
        guard !statusItem.isAttached else {
            programmingError("\(type(of: statusItem)) is already attached")
            return
        }
        statusItems.append(statusItem)
        statusItem.attachNative()
    }

    /// Removes and detaches `statusItem`. Does nothing if it is not attached.
    ///
    /// - Parameter statusItem: The status item to detach.
    public func detach(_ statusItem: StatusItem) {
        guard let index = statusItems.firstIndex(where: { $0 === statusItem }) else {
            return
        }
        // Removed first: closing the item's window calls its didClose(), which may detach status items too.
        statusItems.remove(at: index)
        statusItem.detachNative()
    }

    /// Whether closing `closed` leaves no windows that keep the application running (any remaining non-tool window
    /// keeps it alive; tool windows only trigger termination once all windows except status-item windows are closed).
    static func isLast(_ closed: Window, remaining: [Window]) -> Bool {
        if closed.statusItem != nil {
            return false
        }
        let remaining = remaining.filter { $0.statusItem == nil }
        if remaining.contains(where: { !$0.configuration.platformIsToolWindow }) {
            return false
        }
        return !closed.configuration.platformIsToolWindow || remaining.isEmpty
    }

    /// Presents a standalone system file or directory dialog without a parent window and awaits the result.
    ///
    /// Use this when no window is attached yet (for example, prompting for a workspace folder on launch). When a window
    /// exists, prefer ``Window/present(_:)-(FileDialog<Answer>)``.
    ///
    /// ```swift
    /// func didFinishLaunching() {
    ///     Task {
    ///         guard let folder = await Desktop.shared.present(.openDirectory) else {
    ///             return Desktop.shared.terminate()
    ///         }
    ///         Desktop.shared.attach(ProjectWindow(folder: folder))
    ///     }
    /// }
    /// ```
    ///
    /// Call only after launching completes. Only one standalone dialog may be active at a time (a concurrent call logs
    /// a warning and returns an empty/cancelled answer); cancelling the awaiting Task dismisses the dialog as
    /// cancelled. Window-owned dialogs do not conflict with standalone dialogs.
    ///
    /// - Parameter dialog: The file dialog to present, such as ``FileDialog/openFile``.
    /// - Returns: Selected URLs, or `nil` / an empty array if cancelled.
    public func present<Answer>(_ dialog: FileDialog<Answer>) async -> Answer {
        await dialog.answer(dialogs.present(dialog.request, on: nil, owner: "Desktop"))
    }

    /// Re-reads ``DesktopDelegate/menuBar`` and updates the application's menus incrementally.
    ///
    /// Call whenever application menu state changes. Without a delegate, the platform default applies
    /// (``MenuBar/standard`` on macOS; none on Windows and Linux).
    ///
    /// ```swift
    /// final class AppDelegate: DesktopDelegate {
    ///     var isPlaying = false {
    ///         didSet { Desktop.shared.updateMenuBar() }
    ///     }
    ///
    ///     var menuBar: MenuBar? {
    ///         MenuBar {
    ///             Menu.application
    ///             Menu("&Controls") {
    ///                 MenuItem(isPlaying ? "&Pause" : "&Play", shortcut: "p") {
    ///                     self.isPlaying.toggle()
    ///                 }
    ///             }
    ///             Menu.window
    ///         }
    ///     }
    /// }
    /// ```
    ///
    /// On macOS, this sets the top screen menu bar whenever the main window has no menu bar of its own. On Windows and
    /// Linux, it displays inside the first attached window (unless that window has its own menu bar), and closing that
    /// window leaves remaining windows without an application menu bar.
    ///
    /// Calling this before ``run(prewarmsWebView:)`` stores the initial bar for launch. Calling it re-entrantly from
    /// within the delegate's `menuBar` getter logs a programming error and is ignored.
    public func updateMenuBar() {
        guard !isReadingMenuBar else {
            programmingError("Desktop.updateMenuBar() was called while the delegate's menuBar was being read")
            return
        }
        isReadingMenuBar = true
        let bar = delegate.map(\.menuBar) ?? MenuBar.platformDefault
        isReadingMenuBar = false
        platform.setMenuBar(bar.map { ResolvedMenuBar($0, identities: menuIdentities, owner: "the application") })
        for window in windows {
            window.resolveHotkeys()
        }
    }

    /// Requests graceful application termination.
    ///
    /// Queries each attached window's ``Window/shouldClose()`` in order, followed by
    /// ``DesktopDelegate/shouldTerminate()``. Any `false` response aborts termination; otherwise
    /// ``DesktopDelegate/willTerminate()`` runs and the process exits.
    ///
    /// Because confirmation is asynchronous, this method returns immediately. Concurrent requests while a termination
    /// check is already in flight are ignored.
    public func terminate() {
        // Resolve async confirmation before invoking the platform terminator: AppKit's `.terminateLater` runs a nested
        // modal loop that will not drain MainActor tasks queued from another MainActor context.
        _ = askToTerminate { [platform] answer in
            if answer {
                platform.terminate()
            }
        }
    }

    /// Opens `url` in the user's configured external handler application (for instance, the default browser for web
    /// URLs or mail client for `mailto:`).
    ///
    /// Recommended for external pages such as OAuth sign-in flows per RFC 8252 rather than embedding them inside app
    /// windows:
    ///
    /// ```swift
    /// Desktop.shared.openExternally(URL(string: "https://example.com/help")!)
    /// ```
    ///
    /// Returns immediately without waiting for the external application, logging failures to ``SDLogger/swiftDuet``.
    /// In-page links and cross-origin navigations already open externally automatically without calling this method.
    ///
    /// - Parameter url: The URL to open externally.
    public func openExternally(_ url: URL) {
        platform.openExternally(url)
    }

    /// Starts the application and enters its main event loop.
    ///
    /// Call once from the main thread at the application's entry point. On Windows, the entry point must be synchronous
    /// (not `async`).
    ///
    /// On macOS and Linux, WebKit runs pages in a process apart, and `run` starts one before the first window is
    /// attached, and on macOS before AppKit, so that the page of that window is ready sooner. On Windows, `run` starts
    /// WebView2 before the first window is attached. An application that opens no window when it launches, such as one
    /// that lives in the menu bar, has no use for it, and avoids it with `prewarmsWebView`:
    ///
    /// ```swift
    /// Desktop.shared.showsDockIcon = false
    /// Desktop.shared.delegate = AppDelegate()
    /// Desktop.shared.run(prewarmsWebView: false)
    /// ```
    ///
    /// - Parameter prewarmsWebView: Whether to start the web process of the first window before the window is attached.
    ///   The default is `true`. If no window is attached in the first ten seconds, the process ends. It has no effect
    ///   if a window is already attached.
    /// - Returns: Never returns; exits when the application terminates.
    public func run(prewarmsWebView: Bool = true) -> Never {
        precondition(!isRunning, "SwiftDuet: Desktop.run() was called more than once")
        isRunning = true
        // First, because what follows starts AppKit.
        if prewarmsWebView, windows.isEmpty {
            platform.prewarmWebView()
        }
        platform.setShowsDockIcon(showsDockIcon)
        updateMenuBar()
        platform.run()
    }

    /// Cancels every open dialog, standalone or over a window, when the application terminates.
    func cancelDialogs() {
        dialogs.cancel()
        for window in windows {
            window.dialogs.cancel()
        }
    }

    // MARK: Instances

    /// Single-instance identifier derived from ``applicationID``, or `nil` if single-instance mode is disabled. Logs a
    /// programming error if enabled without a valid identifier.
    var singleInstanceID: String? {
        guard delegate?.isSingleInstance == true else {
            return nil
        }
        guard let applicationID, ApplicationIdentifier.isValid(applicationID) else {
            programmingError(
                "The delegate asks for a single instance, but Desktop.shared.applicationID can't name it: "
                    + ApplicationIdentifier.problem(with: applicationID)
            )
            return nil
        }
        return applicationID
    }

    /// Validated schemes from ``urlSchemes``, logging a programming error for each invalid entry.
    var validURLSchemes: [String] {
        urlSchemes.filter { scheme in
            guard URLScheme.isValid(scheme) else {
                programmingError("Desktop.shared.urlSchemes has \"\(scheme)\", which isn't a URL scheme")
                return false
            }
            return true
        }
    }

    /// The identifier with which ``documentTypes`` are registered, or `nil` without types. Logs a programming error if
    /// there are types without a valid ``applicationID``.
    var documentTypesID: String? {
        guard !documentTypes.isEmpty else {
            return nil
        }
        guard let applicationID, ApplicationIdentifier.isValid(applicationID) else {
            programmingError(
                "Desktop.shared.documentTypes can't be registered, because Desktop.shared.applicationID can't name "
                    + "them: " + ApplicationIdentifier.problem(with: applicationID)
            )
            return nil
        }
        return applicationID
    }

    // MARK: Appearance

    /// The appearance last told to the delegate and the windows, or `nil` until the platform first reports one.
    private var toldAppearance: Appearance?

    /// Records the platform's appearance, and tells the delegate and then each attached window when it differs from the
    /// one they were last told.
    ///
    /// The platforms call it when the system announces a change, which on Windows also happens when only the accent
    /// colour changes, so an unchanged appearance tells no one. The first call, which the platform makes when it starts
    /// observing, only records it.
    ///
    /// - Parameter appearance: The system's appearance now.
    func platformAppearanceDidChange(to appearance: Appearance) {
        guard let told = toldAppearance else {
            toldAppearance = appearance
            return
        }
        guard appearance != told else {
            return
        }
        toldAppearance = appearance
        delegate?.didChangeAppearance(to: appearance)
        for window in windows where window.isAttached {
            window.didChangeAppearance(to: appearance)
        }
    }

    /// Handles activation forwarded from a secondary process instance on Windows or Linux.
    ///
    /// Forwards `urls` to ``DesktopDelegate/open(urls:)`` when non-empty; otherwise treats the launch as a reopen
    /// request (querying ``DesktopDelegate/shouldReopen(hasVisibleWindows:)`` and activating the first visible window
    /// that is not a status-item window).
    ///
    /// - Parameter urls: Files or URLs passed on the secondary instance's command line.
    func anotherInstanceDidLaunch(opening urls: [URL]) {
        if !urls.isEmpty {
            delegate?.open(urls: urls)
            return
        }
        let ordinaryWindows = windows.filter { $0.statusItem == nil }
        let hasVisibleWindows = ordinaryWindows.contains(where: \.isVisible)
        guard delegate?.shouldReopen(hasVisibleWindows: hasVisibleWindows) ?? true else {
            return
        }
        ordinaryWindows.first(where: \.isVisible)?.activate()
    }

    /// Queries all attached windows and the delegate to approve termination, delivering the result to `reply`.
    ///
    /// - Returns: `false` if a termination query is already in progress.
    func askToTerminate(then reply: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard !isAskingToTerminate else {
            return false
        }
        isAskingToTerminate = true
        Task {
            let answer = await shouldTerminate()
            isAskingToTerminate = false
            reply(answer)
        }
        return true
    }

    /// Asks each attached window and then the delegate. A single `false` cancels termination, and so does a window that
    /// is already being asked whether it should close, by a request to close it.
    private func shouldTerminate() async -> Bool {
        for window in windows where window.isAttached {
            guard await window.shouldCloseForTermination() else {
                return false
            }
        }
        return await delegate?.shouldTerminate() ?? true
    }
}
