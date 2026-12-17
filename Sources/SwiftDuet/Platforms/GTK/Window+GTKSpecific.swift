// MARK: - Window + GTK

public extension Window {
    /// Displays a native overlay view above the web page and any previously added overlays.
    ///
    /// Use an overlay to render content that WebKitGTK cannot handle natively, such as unsupported video formats,
    /// custom OpenGL scenes, or standard GTK widgets. A ``GTKOverlay`` wraps a GTK widget populated by the application.
    /// Your web page keeps layout responsibility: reserve an empty placeholder element, measure its bounding box, and
    /// pass that rectangle to the overlay.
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
    /// Update the placeholder measurement whenever the element's size or the window size changes:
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
    /// Pointer events inside the overlay's rectangle go to the overlay even if it draws transparently; events outside
    /// reach the web page. Focusing a control inside the overlay moves focus away from the web page (firing `blur`)
    /// until focus returns.
    ///
    /// Overlays sit above all web page content—including HTML menus and dialogs—and are neither clipped by
    /// `overflow: hidden` nor scrolled by page containers, so hide or reposition the overlay when page UI covers it.
    /// Because frame updates arrive asynchronously over IPC, overlays inside scrolling or animated containers lag
    /// slightly behind the page. SwiftDuet's modal dialogs render above overlays and block all input to them while
    /// shown.
    ///
    /// Overlays belong to the attached native window and are detached when the window closes (preserving their state),
    /// so add them in ``didAttach()`` each time the window attaches. ``StatusItem`` windows support overlays as well.
    /// Re-adding an overlay already in the window brings it to the top; adding an overlay from another window moves it
    /// to this window.
    ///
    /// Calling this on an unattached window logs a programming error and has no effect. Because ``GTKOverlay`` is
    /// Linux-specific, guard calls with `#if os(Linux)`.
    ///
    /// - Parameter overlay: The overlay to display above the web page.
    func addOverlay(_ overlay: GTKOverlay) {
        guard let native else {
            programmingError("\(type(of: self)).addOverlay(_:) was called on a window that is not attached")
            return
        }
        native.addOverlay(overlay)
    }

    /// Removes native overlays above the page matching `shouldBeRemoved`.
    ///
    /// ```swift
    /// removeOverlays { $0 === video }   // Remove a specific overlay
    /// removeOverlays()                  // Remove all overlays
    /// ```
    ///
    /// The predicate is evaluated bottom-to-top for each overlay currently attached to this window (never for the web
    /// page itself). Removed overlays retain their widgets and state and can be re-added later. On an unattached
    /// window, this method does nothing.
    ///
    /// Guard calls with `#if os(Linux)`.
    ///
    /// - Parameter shouldBeRemoved: Predicate returning `true` for overlays to remove; defaults to removing all
    /// overlays.
    func removeOverlays(where shouldBeRemoved: (GTKOverlay) -> Bool = { _ in true }) {
        native?.removeOverlays(where: shouldBeRemoved)
    }
}
