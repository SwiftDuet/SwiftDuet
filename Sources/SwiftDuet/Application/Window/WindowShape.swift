import Foundation

// MARK: - WindowShape

/// Mask shape applied to a borderless window, clipping rendering and passing exterior clicks to windows underneath.
///
/// Provide a shape by overriding ``Window/shape(for:)``; SwiftDuet calls it whenever the content size changes so the
/// shape tracks resizing dynamically:
///
/// ```swift
/// override func shape(for size: Size) -> WindowShape {
///     .roundedRectangle(cornerRadius: 16)
/// }
/// ```
///
/// Because the shape masks the entire window including the web page, no page transparency or private macOS APIs are
/// required. Only borderless windows configured with ``WindowConfiguration/frameless(_:)`` can use shapes other than
/// ``rectangle``.
///
/// Supported on macOS; Windows and Linux keep rectangular windows.
public enum WindowShape: Sendable, Hashable {
    /// Corner curve geometry for rounded-rectangle window shapes.
    public enum CornerStyle: Sendable, Hashable {
        /// Circular quarter-circle arcs matching CSS `border-radius`.
        case circular

        /// Smooth continuous squircle curves whose curvature increases gradually from straight edges, matching native
        /// macOS windows and app icons.
        case continuous
    }

    /// Standard unclipped rectangle (default).
    case rectangle

    /// Rectangle with rounded corners (radius is clamped to half the shorter dimension).
    ///
    /// - Parameters:
    ///   - cornerRadius: Non-negative corner radius in points.
    ///   - style: Corner curve style; defaults to ``CornerStyle/continuous`` (matching macOS windows).
    case roundedRectangle(cornerRadius: Double, style: CornerStyle = .continuous)

    /// Clipped to the interior of a vector path in top-left content coordinates (`y` increasing downwards).
    ///
    /// Filled using the non-zero winding rule (counter-wound subpaths cut holes). Construct the path dynamically from
    /// the
    /// `size` passed to ``Window/shape(for:)``:
    ///
    /// ```swift
    /// override func shape(for size: Size) -> WindowShape {
    ///     .path(ShapePath {
    ///         $0.addEllipse(in: Rect(x: 0, y: 0, width: size.width, height: size.height))
    ///     })
    /// }
    /// ```
    ///
    /// An empty path hides the entire window.
    ///
    /// - Parameter path: Outline defining the visible window region.
    case path(ShapePath)

    /// Clipped to the opaque pixels of a 9-sliced PNG image stretched across the content area.
    ///
    /// `insets` divide the image into 9 regions: unstretched corners, horizontally stretched top/bottom edges,
    /// vertically stretched left/right edges, and a bi-directionally stretched centre (pass ``EdgeInsets/zero`` to
    /// stretch uniformly). Zero-alpha pixels become transparent click-through regions; partial alpha yields soft edges.
    ///
    /// ```swift
    /// let mask = try Data(contentsOf: Bundle.module.url(forResource: "Mask", withExtension: "png")!)
    ///
    /// override func shape(for size: Size) -> WindowShape {
    ///     .image(png: mask, scale: 2, insets: EdgeInsets(all: 24))
    /// }
    /// ```
    ///
    /// Non-PNG image data logs an error and keeps the window rectangular.
    ///
    /// - Parameters:
    ///   - png: PNG image data with an alpha channel.
    ///   - scale: Pixel density factor (e.g. `2` for Retina `@2x` assets). Must be positive; defaults to `1`.
    ///   - insets: Non-negative unstretched edge insets in points; defaults to ``EdgeInsets/zero``.
    case image(png: Data, scale: Double = 1, insets: EdgeInsets = .zero)

    /// Human-readable validation error if the shape cannot be rendered, or `nil` if valid.
    var problem: String? {
        switch self {
        case .rectangle:
            return nil
        case let .roundedRectangle(cornerRadius, _):
            guard cornerRadius.isFinite, cornerRadius >= 0 else {
                return "a rounded rectangle with a corner radius of \(cornerRadius)"
            }
            return nil
        case let .path(path):
            guard path.isFinite else {
                return "a path with a coordinate that isn't a finite number"
            }
            return nil
        case let .image(_, scale, insets):
            guard scale.isFinite, scale > 0 else {
                return "an image with a scale of \(scale)"
            }
            let values = [insets.top, insets.left, insets.bottom, insets.right]
            guard values.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
                return "an image with negative or infinite insets"
            }
            return nil
        }
    }
}

// MARK: - ShapePath

/// Vector outline composed of lines and Bézier curves for ``WindowShape/path(_:)``.
///
/// Uses top-left content coordinates (`y` increasing downwards, matching CSS). Paths contain one or more subpaths begun
/// via ``move(to:)``:
///
/// ```swift
/// let tab = ShapePath { path in
///     path.move(to: Point(x: 0, y: 24))
///     path.addLine(to: Point(x: 16, y: 0))
///     path.addLine(to: Point(x: 120, y: 0))
///     path.addLine(to: Point(x: 136, y: 24))
///     path.addLine(to: Point(x: size.width, y: 24))
///     path.addLine(to: Point(x: size.width, y: size.height))
///     path.addLine(to: Point(x: 0, y: size.height))
///     path.closeSubpath()
/// }
/// ```
///
/// Segments added before an initial ``move(to:)`` implicitly start from `(0, 0)`.
public struct ShapePath: Sendable, Hashable {
    /// Segment instruction within a path.
    enum Element: Sendable, Hashable {
        /// Begins a new subpath at the given point.
        case move(Point)
        /// Draws a straight line to the given point.
        case line(Point)
        /// Draws a quadratic Bézier curve to the given point.
        case quadCurve(Point, control: Point)
        /// Draws a cubic Bézier curve to the given point.
        case curve(Point, control1: Point, control2: Point)
        /// Closes the current subpath back to its origin.
        case close
    }

    /// Ordered path segments.
    private(set) var elements: [Element] = []

    /// Whether the path contains no elements.
    public var isEmpty: Bool {
        elements.isEmpty
    }

    /// Creates an empty path.
    public init() {
    }

    /// Creates a path constructed inside `draw`.
    ///
    /// ```swift
    /// let diamond = ShapePath { path in
    ///     path.move(to: Point(x: 50, y: 0))
    ///     path.addLine(to: Point(x: 100, y: 50))
    ///     path.addLine(to: Point(x: 50, y: 100))
    ///     path.addLine(to: Point(x: 0, y: 50))
    ///     path.closeSubpath()
    /// }
    /// ```
    ///
    /// - Parameter draw: Closure that populates the path's segments.
    public init(_ draw: (inout ShapePath) -> Void) {
        draw(&self)
    }

    /// Begins a new subpath at `point`.
    ///
    /// - Parameter point: Subpath starting point.
    public mutating func move(to point: Point) {
        elements.append(.move(point))
    }

    /// Appends a straight line from the current point to `point`.
    ///
    /// - Parameter point: Line end point.
    public mutating func addLine(to point: Point) {
        startIfNeeded()
        elements.append(.line(point))
    }

    /// Appends a quadratic Bézier curve from the current point to `point`.
    ///
    /// - Parameters:
    ///   - point: Curve end point.
    ///   - control: Quadratic control point.
    public mutating func addQuadCurve(to point: Point, control: Point) {
        startIfNeeded()
        elements.append(.quadCurve(point, control: control))
    }

    /// Appends a cubic Bézier curve from the current point to `point`.
    ///
    /// - Parameters:
    ///   - point: Curve end point.
    ///   - control1: Control point near the start point.
    ///   - control2: Control point near the end point.
    public mutating func addCurve(to point: Point, control1: Point, control2: Point) {
        startIfNeeded()
        elements.append(.curve(point, control1: control1, control2: control2))
    }

    /// Closes the current subpath with a straight segment back to its starting point (no-op if empty).
    public mutating func closeSubpath() {
        guard !elements.isEmpty else {
            return
        }
        elements.append(.close)
    }

    /// Appends a clockwise rectangular subpath starting at `rect`'s top-left corner.
    ///
    /// - Parameter rect: Rectangle bounds.
    public mutating func addRect(_ rect: Rect) {
        move(to: Point(x: rect.minX, y: rect.minY))
        addLine(to: Point(x: rect.maxX, y: rect.minY))
        addLine(to: Point(x: rect.maxX, y: rect.maxY))
        addLine(to: Point(x: rect.minX, y: rect.maxY))
        closeSubpath()
    }

    /// Appends a clockwise closed ellipse inscribed in `rect` starting from its rightmost point, approximated with four
    /// cubic Bézier curves (within 0.03% of exact radii).
    ///
    /// - Parameter rect: Bounding rectangle for the ellipse.
    public mutating func addEllipse(in rect: Rect) {
        // Control-point handle ratio (4/3 * (sqrt(2) - 1)) for circular/elliptical quarter arcs.
        let kappa = 0.5522847498
        let rx = rect.size.width / 2
        let ry = rect.size.height / 2
        let cx = rect.minX + rx
        let cy = rect.minY + ry
        let ox = rx * kappa
        let oy = ry * kappa
        move(to: Point(x: cx + rx, y: cy))
        addCurve(
            to: Point(x: cx, y: cy + ry),
            control1: Point(x: cx + rx, y: cy + oy),
            control2: Point(x: cx + ox, y: cy + ry)
        )
        addCurve(
            to: Point(x: cx - rx, y: cy),
            control1: Point(x: cx - ox, y: cy + ry),
            control2: Point(x: cx - rx, y: cy + oy)
        )
        addCurve(
            to: Point(x: cx, y: cy - ry),
            control1: Point(x: cx - rx, y: cy - oy),
            control2: Point(x: cx - ox, y: cy - ry)
        )
        addCurve(
            to: Point(x: cx + rx, y: cy),
            control1: Point(x: cx + ox, y: cy - ry),
            control2: Point(x: cx + rx, y: cy - oy)
        )
        closeSubpath()
    }

    /// Starts a subpath at `(0, 0)` if empty so segments added without an explicit move have a starting origin.
    private mutating func startIfNeeded() {
        if elements.isEmpty {
            elements.append(.move(Point(x: 0, y: 0)))
        }
    }

    /// Whether every coordinate in the path is finite.
    var isFinite: Bool {
        elements.allSatisfy { element in
            let points: [Point] = switch element {
            case let .move(point), let .line(point): [point]
            case let .quadCurve(point, control): [point, control]
            case let .curve(point, control1, control2): [point, control1, control2]
            case .close: []
            }
            return points.allSatisfy { $0.x.isFinite && $0.y.isFinite }
        }
    }
}
