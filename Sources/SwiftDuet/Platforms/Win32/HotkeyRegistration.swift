import Synchronization
import WindowsLayer

// MARK: - GlobalHotkeys + Win32

extension GlobalHotkeys {
    /// The hotkeys of Windows.
    static func platformBackend() -> any GlobalHotkeyBackend {
        HotkeyRegistration()
    }
}

// MARK: - HotkeyRegistration

/// Registers global hotkeys with `RegisterHotKey`, on the windows thread.
///
/// A character is taken as the key that types it in the keyboard's layout at the moment of registering.
final class HotkeyRegistration: GlobalHotkeyBackend {
    /// Receives the number of each hotkey pressed. The process has a single list of global hotkeys.
    fileprivate nonisolated static let press = Mutex<(@MainActor @Sendable (MenuItemID) -> Void)?>(nil)
    /// Receives each hotkey that couldn't be registered.
    private var fail: (@MainActor @Sendable (MenuItemID, HotkeyError) -> Void)?

    /// Keeps `press` and `fail`; the windows thread listens to the presses from the first registration.
    func start(
        press: @escaping @MainActor @Sendable (MenuItemID) -> Void,
        fail: @escaping @MainActor @Sendable (MenuItemID, HotkeyError) -> Void
    ) {
        Self.press.withLock { $0 = press }
        self.fail = fail
    }

    /// Registers `hotkeys` in place of those registered before.
    func register(_ hotkeys: [ResolvedHotkey]) {
        let layerHotkeys = hotkeys.compactMap(WLHotkey.init)
        var results = [WLHotkeyResult](repeating: WLHotkeyResult(), count: layerHotkeys.count)
        layerHotkeys.withUnsafeBufferPointer { hotkeys in
            results.withUnsafeMutableBufferPointer { results in
                WLRegisterGlobalHotkeys(hotkeys.baseAddress, hotkeys.count, announceHotkey, results.baseAddress)
            }
        }
        var errors: [MenuItemID: HotkeyError] = [:]
        for (hotkey, result) in zip(layerHotkeys, results) {
            errors[hotkey.identifier] = HotkeyError(result)
        }
        for hotkey in hotkeys where !layerHotkeys.contains(where: { $0.identifier == hotkey.number }) {
            errors[hotkey.number] = .noKey
        }
        for hotkey in hotkeys {
            guard let error = errors[hotkey.number] else {
                continue
            }
            // Once this call returns.
            onMainActor { [fail, number = hotkey.number] in
                fail?(number, error)
            }
        }
    }
}

/// C callback invoked on the windows thread when the user presses a global hotkey.
private func announceHotkey(_ identifier: UInt16) {
    guard let press = HotkeyRegistration.press.withLock({ $0 }) else {
        return
    }
    onMainActor {
        press(identifier)
    }
}

// MARK: - Conversions

extension WLHotkey {
    /// Converts a hotkey for WindowsLayer, or returns `nil` if its shortcut's character can't be a key on Windows.
    init?(_ hotkey: ResolvedHotkey) {
        guard let shortcut = WLShortcut(hotkey.shortcut) else {
            return nil
        }
        self.init(identifier: hotkey.number, shortcut: shortcut)
    }
}

extension HotkeyError {
    /// The error in the result of a registration, or `nil` if it succeeded.
    init?(_ result: WLHotkeyResult) {
        switch result.outcome {
        case .registered: return nil
        case .taken: self = .taken
        case .hasNoKey: self = .noKey
        case .refused: self = .failed("RegisterHotKey: \(WindowsError(result: result.error))")
        }
    }
}
