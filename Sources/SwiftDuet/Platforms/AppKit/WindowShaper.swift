import AppKit
import QuartzCore

// MARK: - ShapedContentView

/// Borderless window content container holding either the webview or its backdrop visual-effect view, allowing the
/// window shape layer mask to clip both.
final class ShapedContentView: NSView {
    /// Hit-test predicate in view coordinates determining whether a point lies inside the window shape. Set by
    /// ``WindowShaper``.
    var covers: (NSPoint) -> Bool = { _ in true }

    /// Creates a container sized to `content`, wrapping and resizing it to match.
    init(content: NSView) {
        super.init(frame: content.frame)
        wantsLayer = true
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    /// Unavailable; containers are always constructed programmatically.
    required init?(coder: NSCoder) {
        nil
    }

    /// Excludes points outside the window shape so clicks pass through to the window frame view (which handles
    /// edge-resizing) rather than reaching the clipped web page.
    override func hitTest(_ point: NSPoint) -> NSView? {
        // `point` is in the superview's coordinate space.
        guard covers(convert(point, from: superview)) else {
            return nil
        }
        return super.hitTest(point)
    }
}

// MARK: - WindowShaper

/// Clips a borderless window to a ``WindowShape`` and passes pointer events outside the shape through to windows
/// beneath.
///
/// The shape is applied as a Core Animation mask on the content view's layer so the page and its background are clipped
/// without needing transparency. While shaped, the window itself becomes non-opaque with a clear background so macOS
/// casts its shadow along the shape. Any visual-effect backdrop receives its own mask image because system materials
/// composite outside Core Animation.
///
/// Because AppKit delivers clicks anywhere inside a window's bounding rectangle, the shaper tracks the pointer with
/// local and global event monitors and toggles `ignoresMouseEvents` whenever the pointer leaves the hit-test region
/// (paused while a mouse button is held so window drags and resizes are uninterrupted). For resizable windows, a narrow
/// border (``resizeEdgeMargin`` along edges and ``resizeCornerMargin`` at corners) stays responsive so users can grab
/// resize handles even when corners are rounded away; clicks there bypass the content view and hit AppKit's frame view.
@MainActor
final class WindowShaper {
    /// Width in points of the edge strip kept interactive on resizable shaped windows so resize cursors work.
    static let resizeEdgeMargin = 4.0

    /// Width and height in points of the corner squares kept interactive on resizable shaped windows.
    static let resizeCornerMargin = 8.0

    /// Mask layer types reused across updates while the shape kind remains unchanged.
    private enum MaskKind {
        /// Plain `CALayer` with corner radius and corner curve.
        case roundedRectangle
        /// `CAShapeLayer` filled with an arbitrary path.
        case path
        /// `CALayer` backed by a 9-sliced CGImage.
        case image
    }

    /// Target AppKit window.
    private let window: NSWindow
    /// Content view whose layer receives the mask.
    let view: ShapedContentView
    /// Visual-effect view behind the webview, if present.
    private let effectView: NSVisualEffectView?
    /// Window class name used in error log messages.
    private let ownerName: String
    /// Last applied shape (before falling back to `.rectangle` if an image fails to decode).
    private var shape = WindowShape.rectangle
    /// Content size when the shape was last applied, or `nil` before initial application.
    private var size: Size?
    /// Hit-test region for the active shape in top-left content coordinates.
    private(set) var hitTest = ShapeHitTest.everywhere
    /// Active layer mask on ``view``, or `nil` when rectangular.
    private var maskLayer: CALayer?
    /// Kind of layer currently stored in ``maskLayer``.
    private var maskKind: MaskKind?
    /// Cached PNG decoding result to avoid re-decoding the same image across resizes.
    private var decoded: (png: Data, image: ShapeImage?)?
    /// Original window opacity and background colour saved while shaped.
    private var opacity: (isOpaque: Bool, background: NSColor)?
    /// Local and global pointer monitors active while shaped.
    private var monitors: [Any] = []
    /// Whether a shadow invalidation pass is already scheduled on the next run-loop turn.
    private var invalidatesShadowSoon = false
    /// Callback invoked when the pointer moves outside the active shape region.
    var mouseLeftShape: () -> Void = {
    }

    /// Whether the window currently has a non-rectangular shape mask.
    var isShaped: Bool {
        maskLayer != nil
    }

    /// Creates a shaper targeting `window`, its ``ShapedContentView``, and optional backdrop `effectView`.
    init(window: NSWindow, view: ShapedContentView, effectView: NSVisualEffectView?, ownerName: String) {
        self.window = window
        self.view = view
        self.effectView = effectView
        self.ownerName = ownerName
        view.covers = { [weak self] point in
            self?.covers(viewPoint: point) ?? true
        }
    }

    // MARK: Applying

    /// Applies `shape` for content `size`, doing nothing if neither has changed.
    func apply(_ shape: WindowShape, size: Size) {
        guard shape != self.shape || size != self.size else {
            return
        }
        self.shape = shape
        self.size = size
        var drawn = shape
        var image: ShapeImage?
        if case let .image(png, _, _) = shape {
            image = decodedImage(png)
            if image == nil {
                drawn = .rectangle
            }
        }
        hitTest = ShapeHitTest(drawn, size: size, image: image)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setMask(for: drawn, image: image)
        CATransaction.commit()
        setEffectMask(for: drawn, image: image)
        updateOpacity()
        if isShaped {
            startFollowingMouse()
            followMouse()
        }
        else {
            stopFollowingMouse()
        }
        invalidateShadowSoon()
    }

    /// Configures the content layer mask for `shape`, reusing ``maskLayer`` when the mask kind is unchanged.
    private func setMask(for shape: WindowShape, image: ShapeImage?) {
        let bounds = view.bounds
        switch shape {
        case .rectangle:
            maskLayer = nil
            maskKind = nil
        case let .roundedRectangle(radius, style):
            let layer = mask(.roundedRectangle) { CALayer() }
            layer.backgroundColor = NSColor.black.cgColor
            layer.frame = bounds
            layer.cornerRadius = min(radius, min(bounds.width, bounds.height) / 2)
            layer.cornerCurve = style == .continuous ? .continuous : .circular
        case let .path(path):
            let layer = mask(.path) { CAShapeLayer() }
            layer.frame = bounds
            layer.fillColor = NSColor.black.cgColor
            layer.fillRule = .nonZero
            // `view` is unflipped, so its CALayer y-axis points upwards.
            layer.path = path.cgPath(transform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: bounds.height))
        case let .image(_, scale, insets):
            guard let image else {
                return
            }
            let layer = mask(.image) { CALayer() }
            layer.contents = image.image
            layer.contentsScale = scale
            layer.contentsGravity = .resize
            layer.contentsCenter = Self.contentsCenter(of: image, scale: scale, insets: insets)
            layer.frame = bounds
        }
        if view.layer?.mask !== maskLayer {
            view.layer?.mask = maskLayer
        }
    }

    /// Returns the existing mask layer if it matches `kind`, or creates and installs a new one.
    private func mask<Layer: CALayer>(_ kind: MaskKind, make: () -> Layer) -> Layer {
        if maskKind == kind, let layer = maskLayer as? Layer {
            return layer
        }
        let layer = make()
        maskLayer = layer
        maskKind = kind
        return layer
    }

    /// Computes the 9-slice `contentsCenter` unit rectangle (with macOS bottom-left layer origin).
    static func contentsCenter(of image: ShapeImage, scale: Double, insets: EdgeInsets) -> CGRect {
        let size = image.size(atScale: scale)
        let insets = NineSlice.clamped(insets, to: size)
        return .init(
            x: insets.left / size.width,
            y: insets.bottom / size.height,
            width: (size.width - insets.left - insets.right) / size.width,
            height: (size.height - insets.top - insets.bottom) / size.height
        )
    }

    /// Updates the visual-effect view's `maskImage` because AppKit blends desktop materials outside Core Animation
    /// masks.
    private func setEffectMask(for shape: WindowShape, image: ShapeImage?) {
        guard let effectView else {
            return
        }
        switch shape {
        case .rectangle:
            effectView.maskImage = nil
        case .roundedRectangle, .path:
            guard case let .path(path) = hitTest else {
                return
            }
            // Draw the hit-test path into a flipped mask image matching its top-left coordinate space.
            effectView.maskImage = NSImage(size: view.bounds.size, flipped: true) { _ in
                guard let context = NSGraphicsContext.current?.cgContext else {
                    return false
                }
                context.setFillColor(NSColor.black.cgColor)
                context.addPath(path)
                context.fillPath(using: .winding)
                return true
            }
        case let .image(_, scale, insets):
            guard let image else {
                return
            }
            let size = image.size(atScale: scale)
            let mask = NSImage(cgImage: image.image, size: NSSize(width: size.width, height: size.height))
            let clamped = NineSlice.clamped(insets, to: size)
            mask.capInsets = NSEdgeInsets(
                top: clamped.top,
                left: clamped.left,
                bottom: clamped.bottom,
                right: clamped.right
            )
            mask.resizingMode = .stretch
            effectView.maskImage = mask
        }
    }

    /// Decodes `png` with single-entry caching, logging an error once if decoding fails.
    private func decodedImage(_ png: Data) -> ShapeImage? {
        if let decoded, decoded.png == png {
            return decoded.image
        }
        let image = ShapeImage(png: png)
        decoded = (png, image)
        if image == nil {
            SDLogger.swiftDuet.error(
                "\(ownerName).shape(for:) returned an image whose bytes aren't a PNG image, so the window stays "
                    + "rectangular"
            )
        }
        return image
    }

    /// Makes the window transparent around clipped areas while shaped, and restores its original opacity and background
    /// afterwards.
    private func updateOpacity() {
        if isShaped {
            if opacity == nil {
                opacity = (window.isOpaque, window.backgroundColor)
                window.isOpaque = false
                window.backgroundColor = .clear
            }
        }
        else if let opacity {
            window.isOpaque = opacity.isOpaque
            window.backgroundColor = opacity.background
            self.opacity = nil
        }
    }

    /// Schedules a window shadow update on the next run-loop turn after the new mask renders, because AppKit does not
    /// automatically recompute shadows when a layer mask changes.
    private func invalidateShadowSoon() {
        guard window.hasShadow, !invalidatesShadowSoon else {
            return
        }
        invalidatesShadowSoon = true
        // DispatchQueue.main also fires during live window resizing.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else {
                    return
                }
                self.invalidatesShadowSoon = false
                self.window.invalidateShadow()
            }
        }
    }

    // MARK: Mouse

    /// Converts a point in `view`'s coordinate system into top-left content coordinates.
    private func contentPoint(atViewPoint point: NSPoint) -> Point {
        Point(x: point.x, y: view.isFlipped ? point.y : view.bounds.height - point.y)
    }

    /// Converts a window-space coordinate into top-left content coordinates, returning `nil` if outside the content
    /// area.
    private func contentPoint(atWindowLocation location: NSPoint) -> Point? {
        let local = view.convert(location, from: nil)
        guard view.bounds.contains(local) else {
            return nil
        }
        return contentPoint(atViewPoint: local)
    }

    /// Whether the active shape contains `location` in window coordinates.
    func covers(windowLocation location: NSPoint) -> Bool {
        guard let point = contentPoint(atWindowLocation: location) else {
            return false
        }
        return hitTest.contains(point)
    }

    /// Whether the active shape contains `point` in `view`'s coordinate system.
    private func covers(viewPoint point: NSPoint) -> Bool {
        hitTest.contains(contentPoint(atViewPoint: point))
    }

    /// Whether the window should accept pointer events at `point` (either inside the shape, or within the resize border
    /// of a resizable non-fullscreen window).
    func takesMouse(at point: Point) -> Bool {
        if hitTest.contains(point) {
            return true
        }
        guard window.styleMask.contains(.resizable), !window.styleMask.contains(.fullScreen) else {
            return false
        }
        return Self.isInResizeMargin(point, of: Size(width: view.bounds.width, height: view.bounds.height))
    }

    /// Whether `point` lies within the edge or corner resize strip of a `size` content rectangle.
    static func isInResizeMargin(_ point: Point, of size: Size) -> Bool {
        let edge = resizeEdgeMargin
        if point.x < edge || point.y < edge || point.x > size.width - edge || point.y > size.height - edge {
            return true
        }
        let corner = resizeCornerMargin
        let isNearASide = point.x < corner || point.x > size.width - corner
        let isNearTopOrBottom = point.y < corner || point.y > size.height - corner
        return isNearASide && isNearTopOrBottom
    }

    /// Updates `window.ignoresMouseEvents` based on whether the pointer currently lies inside the shape or resize
    /// border (paused while any mouse button is held).
    func followMouse() {
        guard !monitors.isEmpty, NSEvent.pressedMouseButtons == 0 else {
            return
        }
        let screenLocation = NSEvent.mouseLocation
        guard window.frame.contains(screenLocation),
              let point = contentPoint(atWindowLocation: window.convertPoint(fromScreen: screenLocation)) else {
            // When the pointer is outside the window bounds, re-enable mouse events so re-entry is tracked normally.
            if window.ignoresMouseEvents {
                window.ignoresMouseEvents = false
            }
            return
        }
        let takesMouse = takesMouse(at: point)
        if window.ignoresMouseEvents == takesMouse {
            window.ignoresMouseEvents = !takesMouse
        }
        if !hitTest.contains(point) {
            mouseLeftShape()
        }
    }

    /// Installs local and global pointer monitors so ``followMouse()`` tracks cursor re-entry even while the window is
    /// ignoring mouse events.
    private func startFollowingMouse() {
        guard monitors.isEmpty else {
            return
        }
        let events: NSEvent.EventTypeMask = [
            .mouseMoved,
            .scrollWheel,
            .leftMouseDragged,
            .rightMouseDragged,
            .otherMouseDragged,
            .leftMouseUp,
            .rightMouseUp,
            .otherMouseUp,
        ]
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            MainActor.assumeIsolated {
                self?.followMouse()
            }
            return event
        }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in
            MainActor.assumeIsolated {
                self?.followMouse()
            }
        }) {
            monitors.append(monitor)
        }
    }

    /// Removes pointer monitors and restores normal mouse event delivery.
    private func stopFollowingMouse() {
        for monitor in monitors {
            NSEvent.removeMonitor(monitor)
        }
        monitors = []
        window.ignoresMouseEvents = false
    }

    /// Tears down pointer monitors and callbacks before window deallocation.
    func tearDown() {
        stopFollowingMouse()
        mouseLeftShape = {
        }
    }
}
