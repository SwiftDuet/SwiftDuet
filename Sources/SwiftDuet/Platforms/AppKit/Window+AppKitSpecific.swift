import AppKit

// MARK: - Window + AppKit

public extension Window {
    /// Shows a view of AppKit above the page, and above the views added before it.
    ///
    /// Use an overlay for what the page can't show itself, such as a map, a scene drawn with Metal, or a view of
    /// SwiftUI in an `NSHostingView`. The page keeps the layout: it leaves an empty element where the view goes,
    /// measures it, and tells the window, which gives the view that frame.
    ///
    /// ```swift
    /// import MapKit
    ///
    /// @Exposed final class MapWindow: Window {
    ///     #if os(macOS)
    ///     private let map = MKMapView()
    ///     #endif
    ///
    ///     override func didAttach() {
    ///         #if os(macOS)
    ///         addOverlay(map)
    ///         #endif
    ///     }
    ///
    ///     @Invocable func placeMap(x: Double, y: Double, width: Double, height: Double) {
    ///         #if os(macOS)
    ///         map.frame = NSRect(x: x, y: y, width: width, height: height)
    ///         #endif
    ///     }
    /// }
    /// ```
    ///
    /// The page measures the element when its size changes, and when the window's does, which can move it:
    ///
    /// ```js
    /// const slot = document.getElementById("map")
    /// const place = () => {
    ///     const rect = slot.getBoundingClientRect()
    ///     MapWindow.placeMap(rect.x, rect.y, rect.width, rect.height)
    /// }
    /// new ResizeObserver(place).observe(slot)
    /// addEventListener("resize", place)
    /// ```
    ///
    /// The view keeps the frame it has, measured in points from the top-left corner of the content area, with `y`
    /// growing downwards, as the page measures its elements: the rectangle that `getBoundingClientRect()` returns is
    /// the view's frame. A view with an empty frame isn't seen until it's given one.
    ///
    /// The view takes the clicks within its frame, whether it draws there or not, and the rest reach the page. A
    /// control that takes the keyboard, such as a text field, takes it from the page, which receives a `blur` event.
    ///
    /// The view is above everything that the page draws, its menus and dialogs too, and the page's elements neither
    /// clip it, as one with `overflow: hidden` would, nor scroll it: hide it, or move it, when the page puts something
    /// over its place. It follows the page's layout a moment later, the time that a message takes to reach the window,
    /// so a view in a part of the page that scrolls, or moves with an animation, trails behind it.
    ///
    /// The overlays belong to the native window. When the window closes, they're removed, and the views are left
    /// without a superview; a window attached again has none, so add them in ``didAttach()``, which is called each time
    /// the window is attached. A ``StatusItem``'s window shows them in its popover. Adding a view that is already an
    /// overlay moves it above the others; adding one of another window's moves it to this one.
    ///
    /// The window must be attached. Adding an overlay to a window that isn't is a programming error, and does nothing.
    /// This method, which takes AppKit's views, exists only on macOS: call it within `#if os(macOS)`.
    ///
    /// - Parameter view: The view to show above the page.
    func addOverlay(_ view: NSView) {
        guard let native else {
            programmingError("\(type(of: self)).addOverlay(_:) was called on a window that is not attached")
            return
        }
        native.addOverlay(view)
    }

    /// Removes the views of AppKit above the page that a closure chooses.
    ///
    /// ```swift
    /// removeOverlays { $0 === map }                    // one view
    /// removeOverlays { $0 is NSHostingView<Legend> }   // the views of a type
    /// removeOverlays()                                 // all of them
    /// ```
    ///
    /// The closure is called with each view added with ``addOverlay(_:)`` that is still there, from the bottom up, and
    /// never with the page. A view that it chooses is left without a superview, as `removeFromSuperview()` leaves it,
    /// which removes an overlay too. A window that isn't attached has no overlays, so then this method does nothing.
    ///
    /// This method, which takes AppKit's views, exists only on macOS: call it within `#if os(macOS)`.
    ///
    /// - Parameter shouldBeRemoved: A closure that takes a view above the page and returns `true` to remove it. By
    /// default, every overlay is removed.
    func removeOverlays(where shouldBeRemoved: (NSView) -> Bool = { _ in true }) {
        native?.removeOverlays(where: shouldBeRemoved)
    }
}
