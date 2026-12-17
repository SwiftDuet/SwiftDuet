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
    /// `false` before ``run()``, so that its icon never appears in the Dock or in the application switcher, and it
    /// doesn't become the active application when it launches. Changed while the application runs, it shows or hides
    /// the icon at once, so an application can have one only while an ordinary window is open:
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
    /// ``run()``:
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
    /// application find each other by it; and it names the application's ``secrets`` in the system's store. Give it
    /// before ``run()``, usually from the `AppIdentity` that `sd-cli bundle` writes in the package's `SDBundlerMailbox`
    /// target, so that it's the identifier of the profile:
    ///
    /// ```swift
    /// Desktop.shared.applicationID = AppIdentity.appID
    /// Desktop.shared.urlSchemes = AppIdentity.urlSchemes
    /// Desktop.shared.delegate = AppDelegate()
    /// Desktop.shared.run()
    /// ```
    ///
    /// It has two elements or more, separated by dots, each of ASCII letters, digits, `_` and `-`, not starting with a
    /// digit, as D-Bus's names do. Another identifier is a programming error, when ``run()`` needs it.
    public var applicationID: String?

    /// The schemes of the URLs that the application opens, such as `myapp` for `myapp://callback?code=1234`.
    ///
    /// When the user, or another application such as the browser after a login, opens a URL of one of these schemes,
    /// the system gives it to ``DesktopDelegate/open(urls:)``, launching the application first if it isn't running.
    /// Each platform learns the schemes in its own way:
    ///
    /// - On macOS, from the bundle's `Info.plist`, `CFBundleURLTypes`, which `sd-cli bundle` writes from the profile's
    ///   `URLSchemes`. This property changes nothing there.
    /// - On Linux, from the application's `.desktop` file, whose `MimeType` has `x-scheme-handler/myapp`, which
    ///   `sd-cli bundle` writes from the profile's `URLSchemes`; `install.sh` makes the application their handler.
    ///   This property changes nothing there either.
    /// - On Windows, which has no file that declares them, from this property: ``run()`` registers each scheme for the
    ///   current user, under `HKEY_CURRENT_USER\Software\Classes`, to open with the executable that is running, and
    ///   registers it again when the executable has moved. A scheme registered by another application is taken over.
    ///
    /// Give them before ``run()``, usually from the `AppIdentity` that `sd-cli bundle` writes, as ``applicationID``
    /// shows, so that they're those of the profile. A scheme is an ASCII letter followed by ASCII letters, digits, `+`,
    /// `-` and `.`; another is a programming error, and isn't registered. The default is none.
    ///
    /// On Windows and Linux, the system opens a URL by launching the application again, so an application that waits
    /// for one, as after a login in the browser, usually sets ``DesktopDelegate/isSingleInstance`` as well, so that the
    /// URL reaches the instance that is waiting.
    public var urlSchemes: [String] = []

    /// The attached status items, in the order they were attached.
    ///
    /// `Desktop` keeps each status item alive, and shown, while it's attached. See ``StatusItem``.
    public private(set) var statusItems: [StatusItem] = []

    /// The user's settings, which the application keeps between launches where each platform keeps them.
    ///
    /// Configure them once, when the application starts, before using them: the configuration says where each platform
    /// keeps them, and creating it reads those saved by earlier launches. Using them before is a programming error.
    ///
    /// ```swift
    /// Desktop.shared.userSettings = UserSettings(
    ///     appKit: AppKitUserSettingsConfiguration(),
    ///     win32: Win32UserSettingsConfiguration(company: "Example", application: "Clicker"),
    ///     linux: LinuxUserSettingsConfiguration(directory: "clicker")
    /// )
    /// ```
    ///
    /// Then read and write them by key:
    ///
    /// ```swift
    /// Desktop.shared.userSettings["showConfirmDialog"] = false
    /// ```
    public var userSettings = UserSettings.unconfigured()

    /// The application's secrets, such as the tokens of a login, which the system keeps encrypted for the user, under
    /// ``applicationID``: in the keychain on macOS, the Credential Manager on Windows and the Secret Service on Linux.
    ///
    /// ```swift
    /// try await Desktop.shared.secrets.set(refreshToken, for: "google.refresh-token")
    /// let refreshToken = try await Desktop.shared.secrets.string(for: "google.refresh-token")
    /// ```
    ///
    /// Using them without a valid ``applicationID`` is a programming error. See ``Secrets``.
    public let secrets = Secrets(service: { Desktop.shared.applicationID }, store: Secrets.platformStore())

    /// The groups of windows whose pages share a web process, which have attached windows, in the order in which their
    /// first window was attached.
    ///
    /// A group is here from when one of its windows is attached until the last of them closes. See
    /// ``WebProcessGroup``.
    public var webProcessGroups: [WebProcessGroup] {
        var groups: [WebProcessGroup] = []
        for window in windows {
            if let group = window.webProcessGroup, !groups.contains(where: { $0 === group }) {
                groups.append(group)
            }
        }
        return groups
    }

    /// Shows the file dialogs that don't belong to a window, one at a time.
    let dialogs = DialogPresenter()
    /// The identifiers of the items of the application's menu bar.
    let menuIdentities = MenuItemIdentities()
    /// The platform's application object and event loop.
    let platform = PlatformApplication()
    /// Whether ``run()`` has been called.
    private(set) var isRunning = false
    /// Whether the windows and the delegate are being asked whether to terminate.
    private var isAskingToTerminate = false
    /// The windows being detached, so that owners that own each other don't detach each other forever.
    private var windowsBeingDetached: Set<ObjectIdentifier> = []
    /// Whether the delegate's ``DesktopDelegate/menuBar`` is being read, so that updating it meanwhile is caught.
    private var isReadingMenuBar = false

    /// Creates the desktop, and with it the platform's application object.
    private init() {
    }

    /// Attaches a window, which creates its native window and webview and starts loading its page.
    ///
    /// The window stays hidden until its page loads; then ``Window/didLoad()`` shows it, unless a subclass changes
    /// that. `Desktop` keeps the window alive until it closes. A closed window can be attached again, which reloads its
    /// page.
    ///
    /// Attaching a window that's already attached is a programming error. So is attaching a window whose configuration
    /// gives it an owner that isn't attached, such as a ``WindowConfiguration/tool(owner:hud:)`` window attached before
    /// its owner; the window is attached anyway.
    ///
    /// - Parameter window: The window to attach.
    public func attach(_ window: Window) {
        attach(window, group: nil)
    }

    /// Attaches a window whose page shares the web process of the other windows of a group, where the platform can do
    /// it.
    ///
    /// The window is attached as with ``attach(_:)``, and its page shares the process of a window of the group that is
    /// attached, or starts one if there's none. The window stays in the group until it closes; a closed window that is
    /// attached again joins the group it's attached in, if any.
    ///
    /// ```swift
    /// let palettes = Desktop.shared.makeWebProcessGroup()
    /// Desktop.shared.attach(ColoursWindow(), in: palettes)
    /// Desktop.shared.attach(BrushesWindow(), in: palettes)
    /// ```
    ///
    /// Pages that share a process share its thread too, and end together if it ends. See ``WebProcessGroup``, which
    /// also says what each platform does.
    ///
    /// - Parameters:
    ///   - window: The window to attach.
    ///   - group: The group whose web process the window's page shares, made with ``makeWebProcessGroup()``.
    public func attach(_ window: Window, in group: WebProcessGroup) {
        attach(window, group: group)
    }

    /// Makes a group of windows whose pages share one web process, where the platform can do it.
    ///
    /// Attach the group's windows with ``attach(_:in:)``. A group has no process until its first window is attached,
    /// and `Desktop` lists it in ``webProcessGroups`` while it has windows. See ``WebProcessGroup``.
    ///
    /// - Returns: A group without windows.
    public func makeWebProcessGroup() -> WebProcessGroup {
        .init()
    }

    /// Attaches a window, in a group whose web process its page shares, or in none.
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

    /// Closes a window without asking ``Window/shouldClose()``, and releases it.
    ///
    /// The windows it owns, such as its ``WindowConfiguration/tool(owner:hud:)`` windows, are closed first, in the same
    /// way. Then the window's native window and webview are destroyed, its ``Window/didClose()`` method is called, and
    /// `Desktop` stops holding it. If it was the application's last window other than its tool windows, and
    /// ``terminatesAfterLastWindowClosed`` is `true`, the application then asks to terminate. Detaching a window that
    /// isn't attached does nothing.
    ///
    /// Calling ``Window/close()`` has the same effect.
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
        // Closing the owned windows changed the list, and so the window's index.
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

    /// Attaches a status item, which shows its icon, with its menu, until it's detached.
    ///
    /// The item's ``StatusItem/icon``, ``StatusItem/toolTip`` and ``StatusItem/menu`` are read now, and again each time
    /// its ``StatusItem/update()`` is called. Status items can be attached before ``run()``. `Desktop` keeps the item
    /// alive until it's detached. A detached item can be attached again.
    ///
    /// ```swift
    /// func didFinishLaunching() {
    ///     Desktop.shared.attach(SyncStatus())
    /// }
    /// ```
    ///
    /// Attaching a status item that's already attached is a programming error, and does nothing.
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

    /// Removes a status item's icon, and releases the item.
    ///
    /// Detaching a status item that isn't attached does nothing.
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

    /// Whether a window that closed was the last that keeps the application running, given the windows that remain: the
    /// last that isn't a tool window, or the last of all in an application that has only tool windows. A status item's
    /// window doesn't count.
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

    /// Shows a system dialog in which the user chooses files or directories, without a window, and waits for the
    /// answer.
    ///
    /// Use it when there's no window the dialog could belong to, such as to choose what to open before the first window
    /// appears. Otherwise, use the window's ``Window/present(_:)-(FileDialog<Answer>)``.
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
    /// Call it after the application has launched. The user can use the application's windows while the dialog is
    /// shown. One dialog is shown at a time: if another is already shown, the new one is ignored, with a warning in the
    /// log, and the answer is the same as when the user cancels. So it is if the task that waits for the dialog is
    /// cancelled, which dismisses it. Dialogs that belong to windows don't count.
    ///
    /// - Parameter dialog: The dialog to show, such as ``FileDialog/openFile``.
    /// - Returns: The URL or URLs the user chose; `nil` or an empty array if the user cancelled.
    public func present<Answer>(_ dialog: FileDialog<Answer>) async -> Answer {
        await dialog.answer(dialogs.present(dialog.request, on: nil, owner: "Desktop"))
    }

    /// Reads the delegate's ``DesktopDelegate/menuBar`` again, and changes the application's menus to match it.
    ///
    /// Call it after the state that the menus show changes. Only what changed is redrawn, so calling it when nothing
    /// did costs little. Without a delegate, the menu bar is the platform's default: ``MenuBar/standard`` on macOS, and
    /// none on Windows.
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
    /// On macOS, the application's menu bar is the one at the top of the screen when the main window has none of its
    /// own. On Windows, it's shown by the first window attached when no other window was, unless that window has a menu
    /// bar of its own, and its shortcuts work only there; when that window closes, the others have no menu bar.
    ///
    /// Before ``run()``, this method only reads the menu bar, which `run()` shows. Calling it while the menu bar is
    /// being read is a programming error, and does nothing.
    public func updateMenuBar() {
        guard !isReadingMenuBar else {
            programmingError("Desktop.updateMenuBar() was called while the delegate's menuBar was being read")
            return
        }
        isReadingMenuBar = true
        let bar = delegate.map(\.menuBar) ?? MenuBar.platformDefault
        isReadingMenuBar = false
        platform.setMenuBar(bar.map { ResolvedMenuBar($0, identities: menuIdentities, owner: "the application") })
    }

    /// Asks the application to terminate.
    ///
    /// Each attached window's ``Window/shouldClose()`` method is asked first, in order, and then the delegate's
    /// ``DesktopDelegate/shouldTerminate()`` method. A single `false` cancels termination. Otherwise, the
    /// delegate's ``DesktopDelegate/willTerminate()`` method is called and the process exits.
    ///
    /// The answer arrives asynchronously, so this method returns before the application terminates. A request made
    /// while another one is being answered is ignored.
    public func terminate() {
        // The answer is found before calling the platform. On AppKit, a request answered later would make AppKit wait
        // in a nested run loop, which does not run main-actor tasks when `terminate()` itself is called from one (for
        // example, when the last window closes), so the answer would never arrive.
        _ = askToTerminate { [platform] answer in
            if answer {
                platform.terminate()
            }
        }
    }

    /// Opens a URL in the application that the user chose for it, such as the browser for a web address.
    ///
    /// The system opens the URL outside the application: an `http` or `https` URL in the user's default browser, a
    /// `mailto` URL in their mail client, and any other in the application registered for its scheme. It's the way to
    /// send the user to a web page, such as a provider's sign-in page in an OAuth login, which RFC 8252 asks native
    /// applications to show in the system's browser rather than in a webview of their own:
    ///
    /// ```swift
    /// Desktop.shared.openExternally(URL(string: "https://example.com/help")!)
    /// ```
    ///
    /// The method returns at once, without waiting for the other application. A URL that can't be opened, because no
    /// application handles its scheme, is logged to ``SDLogger/swiftDuet``.
    ///
    /// The pages themselves don't need it: a link or a navigation of theirs to a web address of another origin already
    /// opens in the browser.
    ///
    /// - Parameter url: The URL to open.
    public func openExternally(_ url: URL) {
        platform.openExternally(url)
    }

    /// Starts the application and runs its event loop.
    ///
    /// Call this method once, from the main thread, at the end of the program's entry point. It shows the menu bar,
    /// installs the delegate, and then handles events until the application terminates.
    ///
    /// On Windows, the entry point can't be `async`.
    ///
    /// - Returns: This method never returns; the process exits when the application terminates.
    public func run() -> Never {
        precondition(!isRunning, "SwiftDuet: Desktop.run() was called more than once")
        isRunning = true
        platform.setShowsDockIcon(showsDockIcon)
        updateMenuBar()
        platform.run()
    }

    // MARK: Instances

    /// The identifier with which the instances of the application find each other, or `nil` if the delegate doesn't
    /// ask for a single instance. Asking for one without a valid ``applicationID`` is a programming error, and leaves
    /// none.
    var singleInstanceID: String? {
        guard delegate?.isSingleInstance == true else {
            return nil
        }
        guard let applicationID, ApplicationIdentifier.isValid(applicationID) else {
            let reason = applicationID.map { "\"\($0)\" isn't an identifier in reverse DNS" } ?? "it's nil"
            programmingError(
                "The delegate asks for a single instance, but Desktop.shared.applicationID can't name it: \(reason)"
            )
            return nil
        }
        return applicationID
    }

    /// The schemes of ``urlSchemes`` that are valid. Each other is a programming error.
    var validURLSchemes: [String] {
        urlSchemes.filter { scheme in
            guard URLScheme.isValid(scheme) else {
                programmingError("Desktop.shared.urlSchemes has \"\(scheme)\", which isn't a URL scheme")
                return false
            }
            return true
        }
    }

    /// Tells the application that another instance of it was launched, which passed it what it was launched to open and
    /// ended, on Windows and Linux.
    ///
    /// The delegate opens the files and URLs; without them, the other instance was launched as the application's icon
    /// is clicked, so the delegate is asked whether to reopen, as on macOS, and the usual reopening activates the first
    /// visible window that isn't a status item's.
    ///
    /// - Parameter urls: The files and URLs that the other instance was launched to open.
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

    /// Asks each attached window and then the delegate whether to terminate, and passes the answer to `reply`.
    ///
    /// - Returns: `false` if another request is already being answered, in which case `reply` isn't called.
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
