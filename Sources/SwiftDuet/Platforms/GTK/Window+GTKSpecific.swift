// MARK: - Window + GTK

public extension Window {
    /// Shows a native view above the page, and above those added before it.
    ///
    /// Use an overlay for what the page can't show itself, such as a video in a format that WebKitGTK doesn't play, a
    /// scene drawn with OpenGL, or one of GTK's widgets. A ``GTKOverlay`` is a widget of GTK's that the application
    /// fills. The page keeps the layout: it leaves an empty element where the overlay goes, measures it, and tells the
    /// window, which gives the overlay that rectangle.
    ///
    /// ```swift
    /// @Exposed final class PlayerWindow: Window {
    ///     #if os(Linux)
    ///     private let video = GTKOverlay { host in
    ///         gtk_box_append(UnsafeMutablePointer(host), gtk_video_new())
    ///     }
    ///     #endif
    ///
    ///     override func didAttach() {
    ///         #if os(Linux)
    ///         addOverlay(video)
    ///         #endif
    ///     }
    ///
    ///     @Invocable func placeVideo(x: Double, y: Double, width: Double, height: Double) {
    ///         #if os(Linux)
    ///         video.setFrame(x: x, y: y, width: width, height: height)
    ///         #endif
    ///     }
    /// }
    /// ```
    ///
    /// The page measures the element when its size changes, and when the window's does, which can move it:
    ///
    /// ```js
    /// const slot = document.getElementById("video")
    /// const place = () => {
    ///     const rect = slot.getBoundingClientRect()
    ///     PlayerWindow.placeVideo(rect.x, rect.y, rect.width, rect.height)
    /// }
    /// new ResizeObserver(place).observe(slot)
    /// addEventListener("resize", place)
    /// ```
    ///
    /// The overlay takes the clicks within its rectangle, whether it draws there or not, and the rest reach the page. A
    /// control that takes the keyboard, such as a text field, takes it from the page, which receives a `blur` event,
    /// and has it again when the user comes back to the window.
    ///
    /// The overlay is above everything that the page draws, its menus and dialogs too, so the page can't draw a video's
    /// buttons over it: put them beside it, or in the overlay. The page's elements neither clip it, as one with
    /// `overflow: hidden` would, nor scroll it: hide it, or move it, when the page puts something over its place. It
    /// follows the page's layout a moment later, the time that a message takes to reach the window, so an overlay in a
    /// part of the page that scrolls, or moves with an animation, trails behind it. A modal dialog of SwiftDuet's is
    /// above the overlays, which receive none of the user's clicks and keys while it's shown.
    ///
    /// The overlays belong to the native window. When the window closes, they're removed, with what is in them kept; a
    /// window attached again has none, so add them in ``didAttach()``, which is called each time the window is
    /// attached. A ``StatusItem``'s window shows them too. Adding an overlay that the window already has moves it above
    /// the others; adding one of another window's moves it to this one.
    ///
    /// The window must be attached. Adding an overlay to a window that isn't is a programming error, and does nothing.
    /// This method, which takes a ``GTKOverlay``, exists only on Linux: call it within `#if os(Linux)`.
    ///
    /// - Parameter overlay: The overlay to show above the page.
    func addOverlay(_ overlay: GTKOverlay) {
        guard let native else {
            programmingError("\(type(of: self)).addOverlay(_:) was called on a window that is not attached")
            return
        }
        native.addOverlay(overlay)
    }

    /// Removes the native views above the page that a closure chooses.
    ///
    /// ```swift
    /// removeOverlays { $0 === video }   // one overlay
    /// removeOverlays()                  // all of them
    /// ```
    ///
    /// The closure is called with each overlay added with ``addOverlay(_:)`` that is still there, from the bottom up,
    /// and never with the page. An overlay that it chooses keeps what is in it, and can be added again. A window that
    /// isn't attached has no overlays, so then this method does nothing.
    ///
    /// This method, which takes a ``GTKOverlay``, exists only on Linux: call it within `#if os(Linux)`.
    ///
    /// - Parameter shouldBeRemoved: A closure that takes an overlay above the page and returns `true` to remove it. By
    /// default, every overlay is removed.
    func removeOverlays(where shouldBeRemoved: (GTKOverlay) -> Bool = { _ in true }) {
        native?.removeOverlays(where: shouldBeRemoved)
    }
}
