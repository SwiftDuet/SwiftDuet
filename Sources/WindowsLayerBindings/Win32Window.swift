import Foundation
import WindowsLayer

// MARK: - Win32Window

/// A Win32 window.
///
/// Sizes and positions are in points, and positions are measured from the top-left corner of the main screen.
@MainActor
public final class Win32Window {
    /// What a window is like. Except for its title and size, it doesn't change.
    public struct Options {
        /// The title bar's text.
        public var title = ""
        /// The size of the content area.
        public var contentSize = CGSize(width: 800, height: 600)
        /// The smallest size the user can give the content area, or `nil` for no minimum.
        public var minimumContentSize: CGSize?
        /// The largest size the user can give the content area, or `nil` for no maximum.
        public var maximumContentSize: CGSize?
        /// The window that this one is always above, if any.
        public var owner: Win32Window?
        /// Whether, without an ``owner``, its owner is the window activated last among the others that are shown and
        /// aren't tool windows, and changes when another is activated. Those windows don't close it when they close.
        public var followsActiveWindow = false
        /// Whether it has a title bar and borders. Without them, the content area fills the window.
        public var hasFrame = true
        /// Whether the user can resize it.
        public var canResize = true
        /// Whether the user can minimise it.
        public var canMinimize = true
        /// Whether the user can maximise it, which they can only if they can resize it.
        public var canMaximize = true
        /// Whether the user can close it.
        public var canClose = true
        /// Whether it has the small title bar of a tool window, and no button in the taskbar.
        public var isToolWindow = false
        /// Whether it's above the ordinary windows of every application.
        public var isTopmost = false
        /// Whether it hides what is behind it even where nothing is drawn.
        public var isOpaque = true
        /// The path of the file of its icon, an `.ico`, or `nil` for the system's.
        public var iconPath: String?
        /// The bytes of a PNG image that is its icon, which is used instead of ``iconPath``, or `nil`.
        public var iconPNG: Data?

        /// Creates the options of an ordinary window.
        public init() {
        }
    }

    /// What happened to a window.
    public enum Event: Sendable, Equatable {
        /// The user asked to close it. It's still open.
        case closeRequested
        /// The size of its content area changed.
        case resized(CGSize)
        /// Its top-left corner moved.
        case moved(CGPoint)
        /// It was minimised.
        case minimized
        /// It was maximised.
        case maximized
        /// It's no longer minimised or maximised.
        case restored
        /// It gained the keyboard's focus.
        case focused
        /// It lost the keyboard's focus.
        case unfocused
        /// The mouse entered its content area.
        case mouseEntered
        /// The mouse left its content area.
        case mouseLeft
        /// The user chose an item of its menu bar, with the mouse, the keyboard or the item's shortcut.
        case menuItemChosen(UInt16)
    }

    /// How insistently a window asks for the user's attention.
    public enum Attention: Sendable, Equatable {
        /// The button in the taskbar that stands for it flashes, then stays highlighted.
        case informational
        /// Its title bar flashes too.
        case critical
    }

    /// An item of a menu bar.
    public struct MenuItem: Sendable, Equatable {
        /// What an item is.
        public enum Kind: Sendable, Equatable {
            /// An item that the user chooses.
            case command
            /// An item that opens a menu, with its items.
            case submenu([MenuItem])
            /// A line between items.
            case separator
        }

        /// A separator.
        public static let separator = MenuItem(kind: .separator, identifier: 0, title: "")

        /// What the item is.
        public var kind: Kind
        /// What identifies it in its events, from 1 to 0xEFFF. A separator has none.
        public var identifier: UInt16
        /// The text, in which `&` marks the mnemonic and `&&` is an `&`.
        public var title: String
        /// Whether the user can choose it.
        public var isEnabled: Bool
        /// Whether it has a check mark.
        public var isChecked: Bool
        /// The key that chooses it, or `nil` for none.
        public var shortcut: Shortcut?
        /// Whether pressing the shortcut chooses the item, before the page receives the key. Otherwise, the shortcut is
        /// only shown, and the key reaches the page.
        public var interceptsShortcut: Bool

        /// Creates an item.
        ///
        /// - Parameters:
        ///   - kind: What the item is.
        ///   - identifier: What identifies it in its events, from 1 to 0xEFFF.
        ///   - title: The text, in which `&` marks the mnemonic.
        ///   - isEnabled: Whether the user can choose it.
        ///   - isChecked: Whether it has a check mark.
        ///   - shortcut: The key that chooses it, or `nil` for none.
        ///   - interceptsShortcut: Whether the shortcut reaches the item before the page.
        public init(
            kind: Kind,
            identifier: UInt16,
            title: String,
            isEnabled: Bool = true,
            isChecked: Bool = false,
            shortcut: Shortcut? = nil,
            interceptsShortcut: Bool = true
        ) {
            self.kind = kind
            self.identifier = identifier
            self.title = title
            self.isEnabled = isEnabled
            self.isChecked = isChecked
            self.shortcut = shortcut
            self.interceptsShortcut = interceptsShortcut
        }
    }

    /// A key, and the modifiers held with it, that chooses an item of a menu bar.
    public struct Shortcut: Sendable, Equatable {
        /// A key of the keyboard.
        public enum Key: Sendable, Equatable {
            /// The key that types a character, which the keyboard's layout says.
            case character(Character)
            case backspace
            case tab
            case `return`
            case escape
            case space
            case pageUp
            case pageDown
            case end
            case home
            case leftArrow
            case upArrow
            case rightArrow
            case downArrow
            case delete
            /// A function key, from F1 to F24.
            case function(Int)
        }

        /// The key.
        public var key: Key
        /// Whether Ctrl is held.
        public var control: Bool
        /// Whether Shift is held.
        public var shift: Bool
        /// Whether Alt is held.
        public var alt: Bool

        /// Creates a shortcut.
        ///
        /// - Parameters:
        ///   - key: The key.
        ///   - control: Whether Ctrl is held.
        ///   - shift: Whether Shift is held.
        ///   - alt: Whether Alt is held.
        public init(_ key: Key, control: Bool = false, shift: Bool = false, alt: Bool = false) {
            self.key = key
            self.control = control
            self.shift = shift
            self.alt = alt
        }

        /// The layer's form of the shortcut, or `nil` for a character that isn't a single UTF-16 unit.
        var native: WLShortcut? {
            var virtualKey: UInt16 = 0
            var character: UInt16 = 0
            switch key {
            case let .character(value):
                guard value.utf16.count == 1, let unit = value.utf16.first else {
                    return nil
                }
                character = unit
            case .backspace: virtualKey = 0x08 // VK_BACK
            case .tab: virtualKey = 0x09 // VK_TAB
            case .return: virtualKey = 0x0D // VK_RETURN
            case .escape: virtualKey = 0x1B // VK_ESCAPE
            case .space: virtualKey = 0x20 // VK_SPACE
            case .pageUp: virtualKey = 0x21 // VK_PRIOR
            case .pageDown: virtualKey = 0x22 // VK_NEXT
            case .end: virtualKey = 0x23 // VK_END
            case .home: virtualKey = 0x24 // VK_HOME
            case .leftArrow: virtualKey = 0x25 // VK_LEFT
            case .upArrow: virtualKey = 0x26 // VK_UP
            case .rightArrow: virtualKey = 0x27 // VK_RIGHT
            case .downArrow: virtualKey = 0x28 // VK_DOWN
            case .delete: virtualKey = 0x2E // VK_DELETE
            case let .function(number):
                guard (1 ... 24).contains(number) else {
                    return nil
                }
                virtualKey = 0x70 + UInt16(number - 1) // VK_F1…VK_F24
            }
            return WLShortcut(virtualKey: virtualKey, character: character, control: control, shift: shift, alt: alt)
        }
    }

    /// Where a window is.
    public struct Geometry: Sendable, Equatable {
        /// The size of the content area.
        public let contentSize: CGSize
        /// The whole window, with its title bar and borders. If it's minimised, where it goes back to.
        public let frame: CGRect
        /// The area of its screen that the taskbar leaves.
        public let screenArea: CGRect
        /// The size of the content area with which the window would fill that area.
        public let largestContentSize: CGSize
    }

    /// What the events pass through, which lives as long as the layer's window.
    private final class Context: @unchecked Sendable {
        /// The window the events are of.
        @MainActor weak var window: Win32Window?
    }

    /// The layer's window, or `nil` once it's closed.
    private(set) var pointer: OpaquePointer?
    /// Receives the events.
    private let receive: @MainActor (Event) -> Void

    /// Creates a hidden window. Its events don't include the changes made before ``startReporting()``.
    ///
    /// The events arrive a moment after they happen, in order, and none arrives after ``close()``.
    ///
    /// - Parameters:
    ///   - options: What the window is like.
    ///   - receive: The function that receives the events.
    /// - Throws: The system's error, if the window can't be created.
    public init(_ options: Options, receive: @escaping @MainActor (Event) -> Void) throws(WindowsError) {
        self.receive = receive
        let context = Context()
        let reference = Unmanaged.passRetained(context)
        var window: OpaquePointer?
        let texts = Texts()
        let result = options.title.withUTF16Text { title in
            var native = WLWindowOptions(
                title: title,
                contentSize: WLSize(options.contentSize),
                minimumContentSize: WLSize(options.minimumContentSize ?? .zero),
                maximumContentSize: WLSize(options.maximumContentSize ?? .zero),
                owner: options.owner?.pointer,
                followsActiveWindow: options.followsActiveWindow,
                hasFrame: options.hasFrame,
                canResize: options.canResize,
                canMinimize: options.canMinimize,
                canMaximize: options.canMaximize,
                canClose: options.canClose,
                isToolWindow: options.isToolWindow,
                isTopmost: options.isTopmost,
                isOpaque: options.isOpaque,
                iconPath: texts.add(options.iconPath),
                iconPNG: nil,
                iconPNGLength: 0
            )
            // The texts and the image must live until the window is created, which the call waits for.
            return withExtendedLifetime(texts) {
                guard let png = options.iconPNG, !png.isEmpty else {
                    return WLWindowCreate(&native, receiveWindowEvent, reference.toOpaque(), &window)
                }
                return png.withUnsafeBytes { bytes in
                    native.iconPNG = bytes.bindMemory(to: UInt8.self).baseAddress
                    native.iconPNGLength = bytes.count
                    return WLWindowCreate(&native, receiveWindowEvent, reference.toOpaque(), &window)
                }
            }
        }
        if result < 0 {
            reference.release()
        }
        try WindowsError.check(result)
        pointer = window
        context.window = self
    }

    isolated deinit {
        close()
    }

    /// Destroys the window and its webview. Afterwards, the window does nothing.
    public func close() {
        if let pointer {
            self.pointer = nil
            WLWindowDestroy(pointer)
        }
    }

    /// Makes every change from now on an event.
    public func startReporting() {
        if let pointer {
            WLWindowStartReporting(pointer)
        }
    }

    /// Win32's handle of the window, an `HWND`, or `nil` once it's closed.
    public var handle: UnsafeMutableRawPointer? {
        pointer.flatMap { WLWindowGetHandle($0) }
    }

    /// Where the window is, with what was asked before taken into account. It's all zero once the window is closed.
    public var geometry: Geometry {
        let geometry = pointer.map { WLWindowGetGeometry($0) } ?? WLWindowGeometry()
        return .init(
            contentSize: CGSize(geometry.contentSize),
            frame: CGRect(geometry.frame),
            screenArea: CGRect(geometry.screenArea),
            largestContentSize: CGSize(geometry.largestContentSize)
        )
    }

    /// Sets the title bar's text.
    ///
    /// - Parameter title: The text.
    public func setTitle(_ title: String) {
        if let pointer {
            title.withUTF16Text { WLWindowSetTitle(pointer, $0) }
        }
    }

    /// Resizes the content area, keeping the window's top-left corner in place.
    ///
    /// - Parameter size: The size of the content area.
    public func setContentSize(_ size: CGSize) {
        if let pointer {
            WLWindowSetContentSize(pointer, WLSize(size))
        }
    }

    /// Moves the window.
    ///
    /// - Parameter position: Where its top-left corner goes, including the frame.
    public func setPosition(_ position: CGPoint) {
        if let pointer {
            WLWindowSetPosition(pointer, WLPoint(x: position.x, y: position.y))
        }
    }

    /// Shows the window and makes it the active one.
    public func show() {
        if let pointer {
            WLWindowShow(pointer)
        }
    }

    /// Shows the window, even if it's minimised, makes it the active one, and brings the application to the front, if
    /// the system allows it.
    public func activate() {
        if let pointer {
            WLWindowActivate(pointer)
        }
    }

    /// Hides the window.
    public func hide() {
        if let pointer {
            WLWindowHide(pointer)
        }
    }

    /// Asks for the user's attention, replacing the window's last request.
    ///
    /// A window that is owned has no button in the taskbar: the button of the owner at the top of its owners stands for
    /// it. The request ends when the window is activated or closed, and, for each window that flashes, when that window
    /// is activated. Nothing happens while the window is the active one.
    ///
    /// - Parameter attention: How insistently to ask.
    public func requestAttention(_ attention: Attention) {
        if let pointer {
            WLWindowRequestAttention(pointer, attention == .critical ? .critical : .informational)
        }
    }

    /// Ends the window's request for the user's attention, if it has one.
    public func cancelAttentionRequest() {
        if let pointer {
            WLWindowRequestAttention(pointer, .none)
        }
    }

    /// Gives the window a menu bar, which replaces the one it had, or takes it away if there are no menus.
    ///
    /// The menu bar is below the title bar, and the content area keeps its size. A window without a frame doesn't show
    /// it, but its shortcuts work. While one of the window's menus is open, the new menu bar waits for it to close.
    ///
    /// - Parameter menus: The menus along the menu bar, each a ``MenuItem/Kind/submenu(_:)``.
    public func setMenuBar(_ menus: [MenuItem]) {
        guard let pointer else {
            return
        }
        let texts = Texts()
        let items = MenuItem.native(menus, texts: texts)
        // The layer copies the items and their texts before it returns.
        withExtendedLifetime(texts) {
            items.withUnsafeBufferPointer { buffer in
                WLWindowSetMenuBar(pointer, buffer.baseAddress, buffer.count)
            }
        }
    }

    /// Does what pressing the window's title bar does: one click moves the window, and two maximise or restore it.
    /// Nothing is done unless the user is pressing the window.
    ///
    /// - Parameter clicks: The number of clicks.
    public func pressTitleBar(clicks: Int) {
        if let pointer {
            WLWindowPressTitleBar(pointer, Int32(clamping: clicks))
        }
    }

    /// Takes an event of the layer's, on the windows' thread, and passes it on to the window.
    fileprivate nonisolated static func receive(_ native: WLWindowEvent, context: UnsafeMutableRawPointer) {
        let reference = Unmanaged<Context>.fromOpaque(context)
        let event: Event
        switch native.kind {
        case .closeRequested: event = .closeRequested
        case .resized: event = .resized(CGSize(native.size))
        case .moved: event = .moved(CGPoint(native.position))
        case .minimized: event = .minimized
        case .maximized: event = .maximized
        case .restored: event = .restored
        case .focused: event = .focused
        case .unfocused: event = .unfocused
        case .mouseEntered: event = .mouseEntered
        case .mouseLeft: event = .mouseLeft
        case .menuItemChosen: event = .menuItemChosen(native.item)
        case .destroyed:
            reference.release()
            return
        }
        let context = reference.takeUnretainedValue()
        onMainActor {
            // It may have been closed meanwhile.
            if let window = context.window, window.pointer != nil {
                window.receive(event)
            }
        }
    }
}

/// Receives the events of the layer's windows.
private func receiveWindowEvent(_ context: UnsafeMutableRawPointer, _ event: UnsafePointer<WLWindowEvent>) {
    Win32Window.receive(event.pointee, context: context)
}

// MARK: - Win32Window.MenuItem + WLMenuItem

extension Win32Window.MenuItem {
    /// The layer's form of items, in order: each followed by its submenu's, whose texts live as long as `texts`.
    static func native(_ items: [Win32Window.MenuItem], texts: Texts) -> [WLMenuItem] {
        var natives: [WLMenuItem] = []
        func add(_ level: [Win32Window.MenuItem]) {
            for item in level {
                var native = WLMenuItem()
                native.identifier = item.identifier
                native.isEnabled = item.isEnabled
                native.isChecked = item.isChecked
                native.interceptsShortcut = item.interceptsShortcut
                if let shortcut = item.shortcut?.native {
                    native.hasShortcut = true
                    native.shortcut = shortcut
                }
                switch item.kind {
                case .command:
                    native.kind = .command
                    native.title = texts.add(item.title)
                    natives.append(native)
                case let .submenu(children):
                    native.kind = .submenu
                    native.title = texts.add(item.title)
                    native.count = children.count
                    natives.append(native)
                    add(children)
                case .separator:
                    native.kind = .separator
                    natives.append(native)
                }
            }
        }
        add(items)
        return natives
    }
}

// MARK: - The layer's measures

extension WLSize {
    /// Creates the layer's form of a size.
    init(_ size: CGSize) {
        self.init(width: size.width, height: size.height)
    }
}

extension CGSize {
    /// Creates a size from the layer's form.
    init(_ size: WLSize) {
        self.init(width: size.width, height: size.height)
    }
}

extension CGPoint {
    /// Creates a point from the layer's form.
    init(_ point: WLPoint) {
        self.init(x: point.x, y: point.y)
    }
}

extension CGRect {
    /// Creates a rectangle from the layer's form.
    init(_ rectangle: WLRect) {
        self.init(origin: CGPoint(rectangle.origin), size: CGSize(rectangle.size))
    }
}
