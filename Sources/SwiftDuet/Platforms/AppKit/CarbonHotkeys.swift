import AppKit
import Carbon.HIToolbox

// MARK: - GlobalHotkeys + AppKit

extension GlobalHotkeys {
    /// The hotkeys of macOS.
    static func platformBackend() -> any GlobalHotkeyBackend {
        CarbonHotkeys()
    }
}

// MARK: - CarbonHotkeys

/// Registers global hotkeys with Carbon's `RegisterEventHotKey`, the only public function for them that needs no
/// permission from the user and works in the App Sandbox.
///
/// It takes the code of a key, not a character, so the hotkeys are registered again when the user changes the
/// keyboard's
/// layout.
final class CarbonHotkeys: GlobalHotkeyBackend {
    /// Tells SwiftDuet's hotkeys from others in the process ("SDhk").
    fileprivate nonisolated static let signature: OSType = 0x5344_686B

    /// Receives the number of each hotkey pressed.
    private var press: (@MainActor @Sendable (MenuItemID) -> Void)?
    /// Receives each hotkey that couldn't be registered.
    private var fail: (@MainActor @Sendable (MenuItemID, HotkeyError) -> Void)?
    /// The hotkeys to have registered.
    private var hotkeys: [ResolvedHotkey] = []
    /// What Carbon gave for each hotkey that is registered.
    private(set) var registrations: [EventHotKeyRef] = []

    /// Listens to the presses, and to the changes of the keyboard's layout, until the process exits.
    func start(
        press: @escaping @MainActor @Sendable (MenuItemID) -> Void,
        fail: @escaping @MainActor @Sendable (MenuItemID, HotkeyError) -> Void
    ) {
        self.press = press
        self.fail = fail
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // Retained for good, as the handler is never removed.
        let context = Unmanaged.passRetained(self).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), handleHotkey, 1, &event, context, nil)
        if status != noErr {
            SDLogger.swiftDuet.warning("Global hotkeys won't work: InstallEventHandler failed with \(status)")
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.registerAll()
            }
        }
    }

    /// Registers `hotkeys` in place of those registered before.
    func register(_ hotkeys: [ResolvedHotkey]) {
        self.hotkeys = hotkeys
        registerAll()
    }

    /// Registers the hotkeys for the keyboard's layout as it is now, in place of those registered before.
    private func registerAll() {
        for registration in registrations {
            UnregisterEventHotKey(registration)
        }
        registrations = []
        guard !hotkeys.isEmpty else {
            return
        }
        let layout = KeyboardLayout()
        for hotkey in hotkeys {
            guard let key = hotkey.shortcut.carbonKey(in: layout) else {
                report(.noKey, of: hotkey)
                continue
            }
            var registration: EventHotKeyRef?
            let status = RegisterEventHotKey(
                key.code,
                key.modifiers,
                EventHotKeyID(signature: Self.signature, id: UInt32(hotkey.number)),
                GetApplicationEventTarget(),
                OptionBits(kEventHotKeyNoOptions),
                &registration
            )
            if status == noErr, let registration {
                registrations.append(registration)
            }
            else {
                report(status == eventHotKeyExistsErr ? .taken : .failed("RegisterEventHotKey: \(status)"), of: hotkey)
            }
        }
    }

    /// Tells that `hotkey` couldn't be registered, once the call that registers it returns.
    private func report(_ error: HotkeyError, of hotkey: ResolvedHotkey) {
        Task { [fail, number = hotkey.number] in
            fail?(number, error)
        }
    }

    /// Passes on the press of the hotkey with `number`.
    fileprivate func pressed(_ number: UInt32) {
        press?(MenuItemID(truncatingIfNeeded: number))
    }
}

/// Carbon's handler of the presses of hotkeys, whose data is the retained ``CarbonHotkeys``. The main thread's event
/// loop calls it.
private func handleHotkey(
    _ next: EventHandlerCallRef?,
    _ event: EventRef?,
    _ data: UnsafeMutableRawPointer?
) -> OSStatus {
    var hotkey = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotkey
    )
    guard status == noErr, hotkey.signature == CarbonHotkeys.signature, let data else {
        return OSStatus(eventNotHandledErr)
    }
    let hotkeys = Unmanaged<CarbonHotkeys>.fromOpaque(data).takeUnretainedValue()
    let number = hotkey.id
    MainActor.assumeIsolated {
        hotkeys.pressed(number)
    }
    return noErr
}

// MARK: - KeyboardLayout

/// The keys that type each character in the user's current keyboard layout.
struct KeyboardLayout {
    /// A key, and whether it types the character only with Shift.
    struct Key: Equatable {
        /// Virtual key code.
        let code: UInt32
        /// Whether Shift has to be held.
        let needsShift: Bool
    }

    /// The key of each character.
    private var keys: [String: Key] = [:]

    /// Reads the current layout. If it can't be read, no character has a key.
    init() {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return
        }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else {
            return
        }
        withExtendedLifetime(data) {
            bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
                for needsShift in [false, true] {
                    // The keypad's keys, 65 to 92, type what others do.
                    for code in Array(UInt16(0) ..< 65) + Array(93 ..< 128) {
                        if let text = Self.text(of: code, withShift: needsShift, in: layout), keys[text] == nil {
                            keys[text] = Key(code: UInt32(code), needsShift: needsShift)
                        }
                    }
                }
            }
        }
    }

    /// The key that types `character` by itself, or else with Shift, or `nil` if there's none.
    func key(typing character: Character) -> Key? {
        keys[String(character)]
    }

    /// What the key with `code` types in `layout`, or `nil` if it types nothing.
    private static func text(
        of code: UInt16,
        withShift: Bool,
        in layout: UnsafePointer<UCKeyboardLayout>
    ) -> String? {
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(
            layout,
            code,
            UInt16(kUCKeyActionDisplay),
            withShift ? UInt32(shiftKey >> 8) : 0,
            UInt32(LMGetKbdType()),
            OptionBits(kUCKeyTranslateNoDeadKeysMask),
            &deadKeys,
            characters.count,
            &length,
            &characters
        )
        return status == noErr && length > 0 ? String(decoding: characters.prefix(length), as: UTF16.self) : nil
    }
}

// MARK: - KeyboardShortcut + Carbon

extension KeyboardShortcut {
    /// The shortcut as Carbon takes it, a key code and its modifiers, or `nil` if no key of `layout` types its
    /// character.
    func carbonKey(in layout: KeyboardLayout) -> (code: UInt32, modifiers: UInt32)? {
        var flags = 0
        if modifiers.contains(.command) {
            flags |= cmdKey
        }
        if modifiers.contains(.shift) {
            flags |= shiftKey
        }
        if modifiers.contains(.option) {
            flags |= optionKey
        }
        if modifiers.contains(.control) {
            flags |= controlKey
        }
        let code: Int
        switch key {
        case let .character(character):
            guard let key = layout.key(typing: character) else {
                return nil
            }
            if key.needsShift {
                flags |= shiftKey
            }
            code = Int(key.code)
        case .delete, .backspace: code = kVK_Delete
        case .forwardDelete: code = kVK_ForwardDelete
        case .escape: code = kVK_Escape
        case .return: code = kVK_Return
        case .tab: code = kVK_Tab
        case .space: code = kVK_Space
        case .upArrow: code = kVK_UpArrow
        case .downArrow: code = kVK_DownArrow
        case .leftArrow: code = kVK_LeftArrow
        case .rightArrow: code = kVK_RightArrow
        case .home: code = kVK_Home
        case .end: code = kVK_End
        case .pageUp: code = kVK_PageUp
        case .pageDown: code = kVK_PageDown
        case let .function(number):
            guard Self.functionKeyCodes.indices.contains(number - 1) else {
                return nil
            }
            code = Self.functionKeyCodes[number - 1]
        }
        return (UInt32(code), UInt32(flags))
    }

    /// The codes of F1 to F12, which aren't consecutive.
    private static let functionKeyCodes = [
        kVK_F1,
        kVK_F2,
        kVK_F3,
        kVK_F4,
        kVK_F5,
        kVK_F6,
        kVK_F7,
        kVK_F8,
        kVK_F9,
        kVK_F10,
        kVK_F11,
        kVK_F12,
    ]
}
