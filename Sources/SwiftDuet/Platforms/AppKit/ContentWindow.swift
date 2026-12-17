import AppKit

// MARK: - ContentWindow

/// `NSWindow` subclass backing a ``NativeWindow``.
///
/// Borderless `NSWindow` instances cannot become key or main windows by default, which prevents the web page from
/// receiving keyboard input and disables the Close and Minimize menu items. This subclass overrides those defaults so
/// frameless windows keep both working.
final class ContentWindow: NSWindow {
    /// Allows the window to become the key window even without a title bar.
    override var canBecomeKey: Bool {
        true
    }

    /// Allows the window to become the main window even without a title bar.
    override var canBecomeMain: Bool {
        true
    }

    /// Closes the window cleanly even when there is no title bar close button.
    override func performClose(_ sender: Any?) {
        if !FramelessActions.close(self) {
            super.performClose(sender)
        }
    }

    /// Minimises the window even when there is no title bar minimise button.
    override func performMiniaturize(_ sender: Any?) {
        if !FramelessActions.miniaturize(self) {
            super.performMiniaturize(sender)
        }
    }

    /// Enables the Close and Minimize menu items for borderless windows.
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        FramelessActions.validate(menuItem, in: self) ?? super.validateMenuItem(menuItem)
    }
}

// MARK: - ContentPanel

/// `NSPanel` subclass backing a borderless tool or status-item ``NativeWindow``, preserving keyboard focus and Close/
/// Minimize menu actions while never becoming the main window.
final class ContentPanel: NSPanel {
    /// Allows the panel to become the key window even without a title bar.
    override var canBecomeKey: Bool {
        true
    }

    /// Closes the panel cleanly even when there is no title bar close button.
    override func performClose(_ sender: Any?) {
        if !FramelessActions.close(self) {
            super.performClose(sender)
        }
    }

    /// Minimises the panel even when there is no title bar minimise button.
    override func performMiniaturize(_ sender: Any?) {
        if !FramelessActions.miniaturize(self) {
            super.performMiniaturize(sender)
        }
    }

    /// Enables the Close and Minimize menu items for borderless panels.
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        FramelessActions.validate(menuItem, in: self) ?? super.validateMenuItem(menuItem)
    }
}

// MARK: - FramelessActions

/// Implements Close and Minimize menu actions for borderless windows, where AppKit disables them because no title bar
/// buttons exist.
@MainActor
enum FramelessActions {
    /// Forwards a close attempt to the window delegate. Returns `false` if the window has a title bar or is not
    /// closable.
    static func close(_ window: NSWindow) -> Bool {
        guard !window.styleMask.contains(.titled), window.styleMask.contains(.closable) else {
            return false
        }
        _ = window.delegate?.windowShouldClose?(window)
        return true
    }

    /// Minimises a borderless window. Returns `false` if the window has a title bar or is not miniaturisable.
    static func miniaturize(_ window: NSWindow) -> Bool {
        guard !window.styleMask.contains(.titled), window.styleMask.contains(.miniaturizable) else {
            return false
        }
        window.miniaturize(nil)
        return true
    }

    /// Returns whether Close or Minimize should be enabled for a borderless window, or `nil` to fall back to AppKit.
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

// MARK: - PageContainerView

/// Container view hosting a ``NativeWindow`` webview alongside any AppKit overlays added via ``Window/addOverlay(_:)``.
///
/// The webview fills the container, with overlays stacked above it in insertion order. Each overlay handles hit testing
/// solely within its own frame, allowing clicks outside overlays to pass through to the web page. Flipped coordinates
/// ensure overlay frames match DOM content coordinates from the top-left corner.
final class PageContainerView: NSView {
    /// The underlying webview, always kept as the bottommost subview.
    let page: NSView

    /// Creates a container wrapping `page`, resizing it to fill the container bounds.
    init(page: NSView) {
        self.page = page
        super.init(frame: page.frame)
        page.frame = bounds
        page.autoresizingMask = [.width, .height]
        addSubview(page)
    }

    /// Unavailable; containers are always constructed programmatically.
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("PageContainerView is only made in code")
    }

    /// Uses top-left flipped coordinates matching web page layout (`y` increases downwards).
    override var isFlipped: Bool {
        true
    }

    /// Active overlay views ordered bottom-to-top (all subviews other than the webview).
    var overlays: [NSView] {
        subviews.filter { $0 !== page }
    }
}

// MARK: - AppKitWindowConfiguration.VisualEffect.Material + AppKit

extension AppKitWindowConfiguration.VisualEffect.Material {
    /// Corresponding AppKit visual effect material.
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
    /// Corresponding AppKit visual effect state.
    var native: NSVisualEffectView.State {
        switch self {
        case .followsWindowActiveState: .followsWindowActiveState
        case .active: .active
        case .inactive: .inactive
        }
    }
}
