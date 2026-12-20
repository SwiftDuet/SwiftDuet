import AppKit

// MARK: - SheetHost

/// The windows that hold the sheets of dialogs whose own window isn't on the screen, such as a status item's, which a
/// popover shows instead.
///
/// A sheet of a window that isn't on the screen is never seen, and the dialog never ends. Running the dialog with
/// `runModal()` instead would stop the main actor's other tasks until the user answered, so the sheet goes to a window
/// of its own: transparent, without a frame or a shadow, and letting the mouse through, a third of the way down the
/// main screen, where the sheet looks like a panel of its own.
@MainActor
enum SheetHost {
    /// Returns the window that the sheet of a dialog of `window` goes to: `window` itself, after restoring it if it's
    /// minimised, or a host if it isn't on the screen.
    ///
    /// - Returns: The window for the sheet, and the host again if one was made, which the caller closes when the sheet
    /// ends.
    static func place(for window: NSWindow) -> (sheetWindow: NSWindow, host: NSWindow?) {
        guard window.isVisible || window.isMiniaturized else {
            let host = make()
            return (host, host)
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        return (window, nil)
    }

    /// Makes a window, on the screen, to hold a sheet.
    private static func make() -> NSWindow {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
        let size = NSSize(width: 480, height: 1)
        let frame = NSRect(
            x: screen.midX - size.width / 2,
            y: screen.maxY - screen.height / 3,
            width: size.width,
            height: size.height
        )
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .modalPanel
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.orderFrontRegardless()
        return window
    }

    /// Ends the sheet that `host` holds, if it still does, and closes it.
    static func close(_ host: NSWindow) {
        if let sheet = host.attachedSheet {
            host.endSheet(sheet, returnCode: .abort)
        }
        host.orderOut(nil)
        host.close()
    }
}
