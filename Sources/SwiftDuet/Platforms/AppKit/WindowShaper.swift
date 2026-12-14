import AppKit
import QuartzCore

// MARK: - ShapedContentView

/// The content view of a window without a frame, which holds the page, or the visual effect under it, so that the
/// window's shape can cut both: the shape is its layer's mask.
final class ShapedContentView: NSView {
    /// Whether a point of the view, in its own coordinates, is inside the window's shape. The window's shaper sets it.
    var covers: (NSPoint) -> Bool = { _ in true }

    /// Creates a view the size of `content`, which it holds and keeps at its own size.
    init(content: NSView) {
        super.init(frame: content.frame)
        wantsLayer = true
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    /// Not used: the view is only made in code.
    required init?(coder: NSCoder) {
        nil
    }

    /// Leaves out the points outside the window's shape, so that the page, which isn't drawn there, never receives
    /// their clicks: the window's frame view does, which resizes the window near its edges.
    override func hitTest(_ point: NSPoint) -> NSView? {
        // The point is in the superview's coordinates.
        guard covers(convert(point, from: superview)) else {
            return nil
        }
        return super.hitTest(point)
    }
}

// MARK: - WindowShaper

/// Cuts a window without a frame to its ``WindowShape``, and lets the clicks outside the shape through.
///
/// The shape is the mask of the content view's layer, so it cuts the page, background and all, and nothing needs to be
/// transparent but the window around it. While the window has a shape, it isn't opaque, and its background is clear;
/// its shadow follows the shape. A visual effect behind the page is masked too, with its own mask image, because the
/// system draws a material that blends with what is behind the window outside Core Animation.
///
/// AppKit sends a window the clicks in all of its rectangle, so the shaper follows the mouse, with event monitors in
/// the application and outside it, and makes the window ignore the mouse while it's over a part that the shape leaves
/// out. The monitors only watch the mouse's movements and releases; while a button is pressed, as when the user drags
/// or resizes the window, nothing changes.
///
/// AppKit resizes a window by the edges and the corners of its rectangle, which a shape may leave out, as large rounded
/// corners do. So, while the user can resize the window, it keeps the mouse in a narrow margin along its rectangle,
/// ``resizeEdgeMargin`` points wide and ``resizeCornerMargin`` at the corners, as ordinary windows have an invisible
/// margin to be resized by. The page doesn't receive the clicks there: the content view leaves out the points outside
/// the shape, so they reach the window's frame view, which resizes the window.
@MainActor
final class WindowShaper {
    /// The width, in points, of the margin along the window's edges in which a window that the user can resize keeps
    /// the mouse outside its shape.
    static let resizeEdgeMargin = 4.0

    /// The width and the height, in points, of the margin in each corner of the window in which a window that the user
    /// can resize keeps the mouse outside its shape.
    static let resizeCornerMargin = 8.0

    /// The kinds of mask layer, each of which is reused while the shape keeps its kind.
    private enum MaskKind {
        /// A layer with a background and rounded corners.
        case roundedRectangle
        /// A shape layer filled with a path.
        case path
        /// A layer whose contents are an image.
        case image
    }

    /// The window that the shape cuts.
    private let window: NSWindow
    /// The view whose layer the shape masks.
    let view: ShapedContentView
    /// The visual effect behind the page, if the window has one.
    private let effectView: NSVisualEffectView?
    /// The name of the window's class, for messages.
    private let ownerName: String
    /// The shape that was last applied, before an image that can't be decoded becomes a rectangle.
    private var shape = WindowShape.rectangle
    /// The size that the shape was last applied at, or `nil` before the first one.
    private var size: Size?
    /// The points that the shape covers, in the content area.
    private(set) var hitTest = ShapeHitTest.everywhere
    /// The layer that masks the view's, or `nil` for a rectangle.
    private var maskLayer: CALayer?
    /// What kind of layer ``maskLayer`` is.
    private var maskKind: MaskKind?
    /// The last PNG image decoded, with the image, or `nil` if its bytes aren't one.
    private var decoded: (png: Data, image: ShapeImage?)?
    /// Whether the window was opaque and what its background was before it had a shape, kept while it has one.
    private var opacity: (isOpaque: Bool, background: NSColor)?
    /// The event monitors that follow the mouse, while the window has a shape.
    private var monitors: [Any] = []
    /// Whether the window's shadow will be worked out again at the next turn of the event loop.
    private var invalidatesShadowSoon = false
    /// Called when the mouse moves over a part of the window that the shape leaves out.
    var mouseLeftShape: () -> Void = {
    }

    /// A Boolean value that indicates whether the window has a shape other than a rectangle.
    var isShaped: Bool {
        maskLayer != nil
    }

    /// Creates the shaper of `window`, whose content view is `view`, with `effectView` behind the page if there is one.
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

    /// Cuts the window to `shape` at `size`, the size of the content area. Nothing happens if neither changed.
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

    /// Sets the mask of the view's layer for `shape`, reusing the mask layer while the kind of shape stays the same.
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
            // The view isn't flipped: its layer's y grows upwards.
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

    /// The mask layer of `kind`: the current one if it's of that kind, or a new one made by `make`.
    private func mask<Layer: CALayer>(_ kind: MaskKind, make: () -> Layer) -> Layer {
        if maskKind == kind, let layer = maskLayer as? Layer {
            return layer
        }
        let layer = make()
        maskLayer = layer
        maskKind = kind
        return layer
    }

    /// The part of the image that stretches, in the unit coordinates of a layer's contents, which on macOS start at the
    /// bottom-left corner.
    static func contentsCenter(of image: ShapeImage, scale: Double, insets: EdgeInsets) -> CGRect {
        let size = Size(width: Double(image.width) / scale, height: Double(image.height) / scale)
        let insets = NineSlice.clamped(insets, to: size)
        return .init(
            x: insets.left / size.width,
            y: insets.bottom / size.height,
            width: (size.width - insets.left - insets.right) / size.width,
            height: (size.height - insets.top - insets.bottom) / size.height
        )
    }

    /// Masks the visual effect, if there is one, which the system draws outside Core Animation's masks.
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
            // The outline that the hit test uses, in a flipped image, which is measured as it is.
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
            let size = NSSize(width: Double(image.width) / scale, height: Double(image.height) / scale)
            let mask = NSImage(cgImage: image.image, size: size)
            let clamped = NineSlice.clamped(insets, to: Size(width: size.width, height: size.height))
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

    /// The image of a PNG's bytes, decoded once; `nil`, reported in the log once, if they aren't a PNG image.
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

    /// Makes the window transparent around the shape while it has one, and gives it back its own opacity and background
    /// otherwise.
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

    /// Works the window's shadow out again at the next turn of the event loop, once the new mask has been drawn: AppKit
    /// draws the shadow of a window that isn't opaque around what it shows, and doesn't follow it by itself.
    private func invalidateShadowSoon() {
        guard window.hasShadow, !invalidatesShadowSoon else {
            return
        }
        invalidatesShadowSoon = true
        // The main queue runs during a live resize, too.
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

    /// The point of the content area, measured from its top-left corner, at `location` in the window's coordinates, or
    /// `nil` if it's outside the content area.
    private func contentPoint(atWindowLocation location: NSPoint) -> Point? {
        let local = view.convert(location, from: nil)
        guard view.bounds.contains(local) else {
            return nil
        }
        return Point(x: local.x, y: view.isFlipped ? local.y : view.bounds.height - local.y)
    }

    /// Whether the shape covers `location`, in the window's coordinates; outside the content area, it doesn't.
    func covers(windowLocation location: NSPoint) -> Bool {
        guard let point = contentPoint(atWindowLocation: location) else {
            return false
        }
        return hitTest.contains(point)
    }

    /// Whether the shape covers `point`, in the content view's own coordinates.
    private func covers(viewPoint point: NSPoint) -> Bool {
        hitTest.contains(Point(x: point.x, y: view.isFlipped ? point.y : view.bounds.height - point.y))
    }

    /// Whether the window takes the mouse at `point` of its content area: over its shape, and, if the user can resize
    /// it, in the margin along its rectangle where AppKit resizes it.
    func takesMouse(at point: Point) -> Bool {
        if hitTest.contains(point) {
            return true
        }
        guard window.styleMask.contains(.resizable), !window.styleMask.contains(.fullScreen) else {
            return false
        }
        return Self.isInResizeMargin(point, of: Size(width: view.bounds.width, height: view.bounds.height))
    }

    /// Whether `point` of a content area of `size` is in the margin along its edges, or in the larger one at its
    /// corners, where a window that the user can resize keeps the mouse.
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

    /// Makes the window ignore the mouse while it's over a part that the shape leaves out, outside the margin where the
    /// window is resized, and take it again over the shape, unless a button is pressed.
    func followMouse() {
        guard !monitors.isEmpty, NSEvent.pressedMouseButtons == 0 else {
            return
        }
        let screenLocation = NSEvent.mouseLocation
        guard window.frame.contains(screenLocation),
              let point = contentPoint(atWindowLocation: window.convertPoint(fromScreen: screenLocation)) else {
            // Away from the window, its rectangle receives nothing anyway.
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

    /// Starts following the mouse, in the application and outside it, if it isn't followed already.
    ///
    /// While the window ignores the mouse, its events go to what is under it: another application, whose events the
    /// global monitor sees, or another window of this one, whose events the local monitor sees.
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

    /// Stops following the mouse, and lets the window take it everywhere again.
    private func stopFollowingMouse() {
        for monitor in monitors {
            NSEvent.removeMonitor(monitor)
        }
        monitors = []
        window.ignoresMouseEvents = false
    }

    /// Stops following the mouse, before the window is destroyed.
    func tearDown() {
        stopFollowingMouse()
        mouseLeftShape = {
        }
    }
}
