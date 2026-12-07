import AppKit

// MARK: - ContentWindow

/// The `NSWindow` of a ``NativeWindow``.
///
/// Without a title bar, an `NSWindow` can't become the key window, so the page wouldn't receive the keyboard, and the
/// Close and Minimize menu items would be disabled. This subclass keeps both working.
final class ContentWindow: NSWindow {
    /// Lets the window receive the keyboard, even without a title bar.
    override var canBecomeKey: Bool {
        true
    }

    /// Lets the window become the main window, even without a title bar.
    override var canBecomeMain: Bool {
        true
    }

    /// Closes the window as its close button would, even without a title bar.
    override func performClose(_ sender: Any?) {
        if !FramelessActions.close(self) {
            super.performClose(sender)
        }
    }

    /// Minimises the window as its minimise button would, even without a title bar.
    override func performMiniaturize(_ sender: Any?) {
        if !FramelessActions.miniaturize(self) {
            super.performMiniaturize(sender)
        }
    }

    /// Enables Close and Minimize in the menu for a window without a title bar.
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        FramelessActions.validate(menuItem, in: self) ?? super.validateMenuItem(menuItem)
    }
}

// MARK: - ContentPanel

/// The `NSPanel` of a ``NativeWindow``, which keeps the keyboard and the menu working without a title bar, as
/// ``ContentWindow`` does. Like every panel, it never becomes the main window.
final class ContentPanel: NSPanel {
    /// Lets the panel receive the keyboard, even without a title bar.
    override var canBecomeKey: Bool {
        true
    }

    /// Closes the panel as its close button would, even without a title bar.
    override func performClose(_ sender: Any?) {
        if !FramelessActions.close(self) {
            super.performClose(sender)
        }
    }

    /// Minimises the panel as its minimise button would, even without a title bar.
    override func performMiniaturize(_ sender: Any?) {
        if !FramelessActions.miniaturize(self) {
            super.performMiniaturize(sender)
        }
    }

    /// Enables Close and Minimize in the menu for a panel without a title bar.
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        FramelessActions.validate(menuItem, in: self) ?? super.validateMenuItem(menuItem)
    }
}

// MARK: - FramelessActions

/// What the Close and Minimize menu items do in a window without a title bar, where AppKit has no buttons to press.
@MainActor
enum FramelessActions {
    /// Asks the window's delegate whether to close, as the close button would. Returns `false`, doing nothing, if the
    /// window has a title bar or can't be closed.
    static func close(_ window: NSWindow) -> Bool {
        guard !window.styleMask.contains(.titled), window.styleMask.contains(.closable) else {
            return false
        }
        _ = window.delegate?.windowShouldClose?(window)
        return true
    }

    /// Minimises the window, as the minimise button would. Returns `false`, doing nothing, if the window has a title
    /// bar or can't be minimised.
    static func miniaturize(_ window: NSWindow) -> Bool {
        guard !window.styleMask.contains(.titled), window.styleMask.contains(.miniaturizable) else {
            return false
        }
        window.miniaturize(nil)
        return true
    }

    /// Whether Close or Minimize is enabled in a window without a title bar, or `nil` to let AppKit decide.
    static func validate(_ menuItem: NSMenuItem, in window: NSWindow) -> Bool? {
        guard !window.styleMask.contains(.titled) else {
            return nil
        }
        switch menuItem.action {
        case #selector(NSWindow.performClose(_:)):
            return window.styleMask.contains(.closable)
        case #selector(NSWindow.performMiniaturize(_:)):
            return window.styleMask.contains(.miniaturizable)
        default:
            return nil
        }
    }
}

// MARK: - AppKitWindowConfiguration.VisualEffect.Material + AppKit

extension AppKitWindowConfiguration.VisualEffect.Material {
    /// AppKit's material.
    var native: NSVisualEffectView.Material {
        switch self {
        case .titlebar: .titlebar
        case .selection: .selection
        case .menu: .menu
        case .popover: .popover
        case .sidebar: .sidebar
        case .headerView: .headerView
        case .sheet: .sheet
        case .windowBackground: .windowBackground
        case .hudWindow: .hudWindow
        case .fullScreenUI: .fullScreenUI
        case .toolTip: .toolTip
        case .contentBackground: .contentBackground
        case .underWindowBackground: .underWindowBackground
        case .underPageBackground: .underPageBackground
        }
    }
}

// MARK: - AppKitWindowConfiguration.VisualEffect.State + AppKit

extension AppKitWindowConfiguration.VisualEffect.State {
    /// AppKit's state.
    var native: NSVisualEffectView.State {
        switch self {
        case .followsWindowActiveState: .followsWindowActiveState
        case .active: .active
        case .inactive: .inactive
        }
    }
}
