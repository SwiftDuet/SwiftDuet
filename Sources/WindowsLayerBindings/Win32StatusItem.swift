import Foundation
import WindowsLayer

// MARK: - Win32StatusItem

/// An icon of the application's in the notification area of the taskbar, with a menu, a window, or both.
///
/// It isn't in the notification area until it has an icon. Without a window, a click with either button opens the menu,
/// if the item has one. With one, the primary button is ``Event/clicked``, and the secondary opens the menu, or is
/// ``Event/clicked`` too if there's no menu. The icon comes back by itself after Explorer restarts.
@MainActor
public final class Win32StatusItem {
    /// Where an image of the icon comes from.
    public enum Image: Sendable, Equatable {
        /// The path of an `.ico` file, from which the system takes the closest size.
        case ico(path: String)
        /// The bytes of a PNG image, scaled to the size with its proportions.
        case png(Data)
    }

    /// What happened to an item.
    public enum Event: Sendable, Equatable {
        /// The user clicked the icon, or chose it with the keyboard, to show or hide the item's window.
        case clicked
        /// The user chose an item of its menu.
        case menuItemChosen(UInt16)
    }

    /// What the events pass through, which lives as long as the layer's item.
    private final class Context: @unchecked Sendable {
        /// The item the events are of.
        @MainActor weak var item: Win32StatusItem?
    }

    /// The layer's item, or `nil` once it's closed.
    private var pointer: OpaquePointer?
    /// Receives the events.
    private let receive: @MainActor (Event) -> Void

    /// Creates an item, which isn't in the notification area until it has an icon.
    ///
    /// The events arrive a moment after they happen, in order, and none arrives after ``close()``.
    ///
    /// - Parameter receive: The function that receives the events.
    /// - Throws: The system's error, if the item can't be created.
    public init(receive: @escaping @MainActor (Event) -> Void) throws(WindowsError) {
        self.receive = receive
        let context = Context()
        let reference = Unmanaged.passRetained(context)
        var item: OpaquePointer?
        let result = WLStatusItemCreate(receiveStatusItemEvent, reference.toOpaque(), &item)
        if result < 0 {
            reference.release()
        }
        try WindowsError.check(result)
        pointer = item
        context.item = self
    }

    isolated deinit {
        close()
    }

    /// Removes the icon from the notification area. Afterwards, the item does nothing.
    public func close() {
        if let pointer {
            self.pointer = nil
            WLStatusItemDestroy(pointer)
        }
    }

    /// Gives the item its icon, which it shows in the notification area, or removes it while there are no images.
    ///
    /// The item shows the image for the taskbar's colour, or `image` if that one is `nil`, and changes it when the
    /// colour, or the size of the notification area's icons, changes. An image that can't be used leaves the item with
    /// the icon it had, and a warning is reported.
    ///
    /// - Parameters:
    ///   - image: The image shown on a taskbar of either colour, unless the colour's own is given.
    ///   - lightImage: The image shown on a light taskbar.
    ///   - darkImage: The image shown on a dark taskbar.
    public func setIcon(_ image: Image?, light lightImage: Image?, dark darkImage: Image?) {
        guard let pointer else {
            return
        }
        let texts = Texts()
        // The PNG images' bytes are copied into memory that lives until the layer has copied them.
        var buffers: [UnsafeMutableRawBufferPointer] = []
        defer {
            for buffer in buffers {
                buffer.deallocate()
            }
        }
        func native(_ image: Image?) -> WLIconImage {
            switch image {
            case nil:
                return .init(kind: .none, path: nil, png: nil, pngLength: 0)
            case let .ico(path):
                return .init(kind: .icoFile, path: texts.add(path), png: nil, pngLength: 0)
            case let .png(data):
                let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: max(data.count, 1), alignment: 1)
                buffer.copyBytes(from: data)
                buffers.append(buffer)
                let bytes = buffer.bindMemory(to: UInt8.self).baseAddress
                return .init(kind: .PNG, path: nil, png: bytes.map { UnsafePointer($0) }, pngLength: data.count)
            }
        }
        var images = [native(image), native(lightImage), native(darkImage)]
        // The layer copies the images before it returns.
        withExtendedLifetime(texts) {
            WLStatusItemSetIcon(pointer, &images[0], &images[1], &images[2])
        }
    }

    /// Sets the text shown when the pointer rests on the icon, which is also its label for accessibility.
    ///
    /// - Parameter toolTip: The text, of which the system shows 127 characters at most, or `nil` for none.
    public func setToolTip(_ toolTip: String?) {
        guard let pointer else {
            return
        }
        guard let toolTip else {
            WLStatusItemSetToolTip(pointer, nil)
            return
        }
        toolTip.withUTF16Text { WLStatusItemSetToolTip(pointer, $0) }
    }

    /// Gives the item a menu, which replaces the one it had, or takes it away if there are no items.
    ///
    /// The shortcuts are shown, but only the mnemonics work while the menu is open. While the menu is open, the new one
    /// waits for it to close.
    ///
    /// - Parameter items: The menu's items, with their submenus.
    public func setMenu(_ items: [Win32Window.MenuItem]) {
        guard let pointer else {
            return
        }
        let texts = Texts()
        let natives = Win32Window.MenuItem.native(items, texts: texts)
        // The layer copies the items and their texts before it returns.
        withExtendedLifetime(texts) {
            natives.withUnsafeBufferPointer { buffer in
                WLStatusItemSetMenu(pointer, buffer.baseAddress, buffer.count)
            }
        }
    }

    /// Says whether a click on the icon shows a window, so that it's ``Event/clicked`` instead of opening the menu.
    ///
    /// - Parameter hasWindow: Whether a click shows a window.
    public func setHasWindow(_ hasWindow: Bool) {
        if let pointer {
            WLStatusItemSetHasWindow(pointer, hasWindow)
        }
    }

    /// Moves a window beside the icon, between the icon and the rest of the screen, within the area that the taskbar
    /// leaves; or, if the system doesn't say where the icon is, beside the pointer.
    ///
    /// - Parameter window: The window.
    public func place(_ window: Win32Window) {
        if let pointer, let windowPointer = window.pointer {
            WLStatusItemPlaceWindow(pointer, windowPointer)
        }
    }

    /// A Boolean value that indicates whether the pointer is over the icon.
    public var containsPointer: Bool {
        pointer.map { WLStatusItemContainsPointer($0) } ?? false
    }

    /// Takes an event of the layer's, on the windows' thread, and passes it on to the item.
    fileprivate nonisolated static func receive(_ native: WLStatusItemEvent, context: UnsafeMutableRawPointer) {
        let reference = Unmanaged<Context>.fromOpaque(context)
        let event: Event
        switch native.kind {
        case .clicked: event = .clicked
        case .menuItemChosen: event = .menuItemChosen(native.item)
        case .destroyed:
            reference.release()
            return
        }
        let context = reference.takeUnretainedValue()
        onMainActor {
            // It may have been closed meanwhile.
            if let item = context.item, item.pointer != nil {
                item.receive(event)
            }
        }
    }
}

/// Receives the events of the layer's status items.
private func receiveStatusItemEvent(_ context: UnsafeMutableRawPointer, _ event: UnsafePointer<WLStatusItemEvent>) {
    Win32StatusItem.receive(event.pointee, context: context)
}
