// MARK: - GlobalHotkeys

/// Keeps ``Desktop/globalHotkeys`` registered with the system, and gives each press to the window or to the hotkey that
/// responds to it.
@MainActor
final class GlobalHotkeys {
    /// The attached windows.
    private let windows: @MainActor () -> [Window]
    /// Receives each hotkey that couldn't be registered, and why.
    private let fail: @MainActor (Hotkey, HotkeyError) -> Void
    /// The platform's hotkeys.
    private let backend: any GlobalHotkeyBackend
    /// Number allocator for the hotkeys.
    private let identities = MenuItemIdentities()
    /// The hotkeys without those that break a rule.
    private var resolved = ResolvedHotkeys()
    /// Whether the application finished launching, before which nothing is registered.
    private var isStarted = false

    /// Creates the application's global hotkeys.
    ///
    /// - Parameters:
    ///   - backend: The platform's hotkeys, or a test's.
    ///   - windows: Returns the attached windows.
    ///   - fail: Receives each hotkey that couldn't be registered, and why.
    init(
        backend: any GlobalHotkeyBackend,
        windows: @escaping @MainActor () -> [Window],
        fail: @escaping @MainActor (Hotkey, HotkeyError) -> Void
    ) {
        self.backend = backend
        self.windows = windows
        self.fail = fail
    }

    /// Replaces the hotkeys. The system hears of it only if they differ in more than their actions, because on Linux
    /// the desktop may ask the user about them again.
    func set(_ hotkeys: [Hotkey]) {
        let previous = resolved
        resolved = ResolvedHotkeys(hotkeys, identities: identities, owner: "the application")
        let isUnchanged = previous.hotkeys.elementsEqual(resolved.hotkeys) { $0.isRegistered(as: $1) }
        if isStarted, !isUnchanged {
            backend.register(resolved.hotkeys)
        }
    }

    /// Registers the hotkeys, and those that replace them from now on. The platforms call it once
    /// ``DesktopDelegate/didFinishLaunching()`` returns.
    func start() {
        isStarted = true
        backend.start(
            press: { [weak self] in self?.press($0) },
            fail: { [weak self] in self?.registrationFailed($0, error: $1) }
        )
        if !resolved.hotkeys.isEmpty {
            backend.register(resolved.hotkeys)
        }
    }

    /// Runs what responds to the global hotkey with `number`: the hotkey with the same shortcut of the window that had
    /// the focus last, among those that have one, or else the global hotkey itself.
    private func press(_ number: MenuItemID) {
        guard let hotkey = resolved.hotkey(number) else {
            return
        }
        let responder = windows()
            .compactMap { window in
                window.resolvedHotkeys.hotkey(with: hotkey.shortcut).map { (order: window.focusOrder, hotkey: $0) }
            }
            .max { $0.order < $1.order }
        (responder?.hotkey ?? hotkey).action()
    }

    /// Logs that the hotkey with `number` couldn't be registered, and tells the application.
    private func registrationFailed(_ number: MenuItemID, error: HotkeyError) {
        guard let hotkey = resolved.hotkey(number) else {
            return
        }
        SDLogger.swiftDuet.warning(
            "The global hotkey '\(hotkey.id)' (\(hotkey.shortcut.text)) couldn't be registered: \(error)"
        )
        fail(hotkey.hotkey, error)
    }
}

// MARK: - GlobalHotkeyBackend

/// What each platform provides (`GlobalHotkeys.platformBackend()`), or a test.
@MainActor
protocol GlobalHotkeyBackend: AnyObject {
    /// Prepares to register hotkeys. Called once, before ``register(_:)``.
    ///
    /// - Parameters:
    ///   - press: Receives the number of each hotkey that the user presses.
    ///   - fail: Receives the number of each hotkey that couldn't be registered, and why, after ``register(_:)``
    ///     returns.
    func start(
        press: @escaping @MainActor @Sendable (MenuItemID) -> Void,
        fail: @escaping @MainActor @Sendable (MenuItemID, HotkeyError) -> Void
    )

    /// Registers `hotkeys` in place of those registered before.
    func register(_ hotkeys: [ResolvedHotkey])
}
