// MARK: - Window + Win32

public extension Window {
    /// Displays a native ``Win32Overlay`` above the page and any previously added overlays.
    ///
    /// Use overlays for native Win32 controls, Direct3D surfaces, or media formats unsupported by WebView2. The web
    /// page reserves an empty placeholder element, measures it, and passes its bounds to the overlay so the native host
    /// tracks its layout.
    ///
    /// ```swift
    /// @Exposed final class PlayerWindow: Window {
    ///     #if os(Windows)
    ///     private let video = Win32Overlay { host in
    ///         // Attach the native player to `host`.
    ///     }
    ///     #endif
    ///
    ///     override func didAttach() {
    ///         #if os(Windows)
    ///         addOverlay(video)
    ///         #endif
    ///     }
    ///
    ///     @Invocable func placeVideo(x: Double, y: Double, width: Double, height: Double) {
    ///         #if os(Windows)
    ///         video.setFrame(x: x, y: y, width: width, height: height)
    ///         #endif
    ///     }
    /// }
    /// ```
    ///
    /// Observe both the placeholder element and window resize events in JavaScript to keep the overlay aligned:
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
    /// Pointer events inside the overlay's bounds go to the overlay rather than the page. Focusing a native control
    /// inside an overlay blurs the page until focus returns to the webview.
    ///
    /// Overlays sit above all web content (including HTML menus and dialogs) and are not clipped or scrolled by CSS;
    /// hide or reposition them when overlapping HTML UI appears. Position updates arrive asynchronously after layout
    /// changes, so fast scrolling or animations can lag slightly. Frameless window resize borders remain above
    /// overlays.
    ///
    /// Overlays are detached automatically when the window closes (preserving their host contents for reuse); re-add
    /// them in ``didAttach()`` when reattaching a window. ``StatusItem`` windows also support overlays. Re-adding an
    /// overlay moves it to the top of the stack; adding an overlay attached to another window transfers it here.
    ///
    /// Calling this on an unattached window is a programming error and does nothing. Available only on Windows; wrap
    /// calls in `#if os(Windows)`.
    ///
    /// - Parameter overlay: The overlay to display above the page.
    func addOverlay(_ overlay: Win32Overlay) {
        guard let native else {
            programmingError("\(type(of: self)).addOverlay(_:) was called on a window that is not attached")
            return
        }
        native.addOverlay(overlay)
    }

    /// Removes overlays above the page matching `shouldBeRemoved`.
    ///
    /// ```swift
    /// removeOverlays { $0 === video }   // remove a single overlay
    /// removeOverlays()                  // remove all overlays
    /// ```
    ///
    /// Evaluates `shouldBeRemoved` for each attached overlay in bottom-to-top order (never for the page itself).
    /// Removed overlays retain their host contents and can be re-added later. Does nothing if the window is not
    /// attached. Available only on Windows; wrap calls in `#if os(Windows)`.
    ///
    /// - Parameter shouldBeRemoved: Predicate returning `true` for overlays to remove. Defaults to removing all
    /// overlays.
    func removeOverlays(where shouldBeRemoved: (Win32Overlay) -> Bool = { _ in true }) {
        native?.removeOverlays(where: shouldBeRemoved)
    }
}
