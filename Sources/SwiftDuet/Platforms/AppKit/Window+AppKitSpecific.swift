import AppKit

// MARK: - Window + AppKit

public extension Window {
    /// Displays an AppKit view above the web page and any previously added overlays.
    ///
    /// Use an overlay for native content that the web page cannot render itself, such as a map, a Metal scene, or a
    /// SwiftUI view wrapped in an `NSHostingView`. Your page keeps layout responsibility: reserve an empty placeholder
    /// element, measure its bounding rectangle, and assign that frame to the view.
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
    /// Recompute and push the frame whenever the placeholder element or window resizes:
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
    /// The view uses standard top-left flipped content coordinates (`y` increases downwards), matching DOM
    /// `getBoundingClientRect()` coordinates directly. Views with an empty frame remain invisible until given a
    /// non-empty frame.
    ///
    /// Pointer events inside the view's frame go to the overlay even if it draws transparently; events outside reach
    /// the web page. Focusing a control inside the view moves focus away from the page (firing `blur`).
    ///
    /// Overlays sit above all web page content—including HTML menus and dialogs—and are neither clipped by
    /// `overflow: hidden` nor scrolled by page containers, so hide or reposition the view when page UI covers it.
    /// Because frame updates arrive asynchronously over IPC, overlays inside scrolling or animated containers lag
    /// slightly behind the page.
    ///
    /// Overlays belong to the attached native window and are removed (detached from their superview) when the window
    /// closes, so add them in ``didAttach()`` each time the window attaches. ``StatusItem`` popover windows also
    /// support overlays. Re-adding an overlay already in the window brings it to the front; adding a view from another
    /// window moves it to this window.
    ///
    /// Calling this on an unattached window logs a programming error and has no effect. Guard calls with `#if
    /// os(macOS)`.
    ///
    /// - Parameter view: The AppKit view to display above the web page.
    func addOverlay(_ view: NSView) {
        guard let native else {
            programmingError("\(type(of: self)).addOverlay(_:) was called on a window that is not attached")
            return
        }
        native.addOverlay(view)
    }

    /// Removes AppKit overlay views above the page matching `shouldBeRemoved`.
    ///
    /// ```swift
    /// removeOverlays { $0 === map }                    // Remove a specific view
    /// removeOverlays { $0 is NSHostingView<Legend> }   // Remove views of a given type
    /// removeOverlays()                                 // Remove all overlays
    /// ```
    ///
    /// The predicate is evaluated bottom-to-top for each overlay currently attached to this window (never for the web
    /// view itself). Matching views are removed from their superview (calling `removeFromSuperview()` directly also
    /// removes an overlay). On an unattached window, this method does nothing.
    ///
    /// Guard calls with `#if os(macOS)`.
    ///
    /// - Parameter shouldBeRemoved: Predicate returning `true` for views to remove; defaults to removing all overlays.
    func removeOverlays(where shouldBeRemoved: (NSView) -> Bool = { _ in true }) {
        native?.removeOverlays(where: shouldBeRemoved)
    }
}
