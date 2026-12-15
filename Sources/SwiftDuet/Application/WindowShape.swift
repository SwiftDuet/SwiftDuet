import Foundation

// MARK: - WindowShape

/// The shape of a window without a frame: what lies outside it isn't drawn, and clicks there reach what is behind the
/// window.
///
/// A window gives its shape by overriding ``Window/shape(for:)``, which SwiftDuet calls with the size of the content
/// area whenever it changes, so the shape follows the window as the user resizes it:
///
/// ```swift
/// override func shape(for size: Size) -> WindowShape {
///     .roundedRectangle(cornerRadius: 16)
/// }
/// ```
///
/// The window is cut to the shape, and its page with it, so the page keeps its own, opaque, background: no transparency
/// is needed, and with it none of Apple's private APIs. Only a window without a frame,
/// ``WindowConfiguration/frameless(_:)``, can have a shape other than ``rectangle``.
///
/// Shapes are drawn on macOS. On Windows and Linux, windows stay rectangular for now.
public enum WindowShape: Sendable, Hashable {
    /// The curve of a rounded rectangle's corners.
    public enum CornerStyle: Sendable, Hashable {
        /// Quarter circles, which meet the straight edges abruptly, as CSS's `border-radius` draws them.
        case circular

        /// Continuous curves, whose curvature grows gradually from the straight edges, like the corners of macOS's own
        /// windows and of Apple's icons: a squircle's.
        case continuous
    }

    /// The whole window, as without a shape. It's the default.
    case rectangle

    /// The window with rounded corners.
    ///
    /// The radius is at most half the shorter side of the window: a larger one gives the ends of a capsule.
    ///
    /// - Parameters:
    ///   - cornerRadius: The radius of the corners, in points. It can't be negative.
    ///   - style: The curve of the corners. The default, ``CornerStyle/continuous``, is the curve of macOS's own
    /// windows.
    case roundedRectangle(cornerRadius: Double, style: CornerStyle = .continuous)

    /// The inside of a path, drawn in the content area, with the origin at its top-left corner and `y` growing
    /// downwards.
    ///
    /// The path is filled with the nonzero winding rule, so a subpath drawn in the opposite direction makes a hole.
    /// Make the path for the size that ``Window/shape(for:)`` receives, as it's asked again at each new size:
    ///
    /// ```swift
    /// override func shape(for size: Size) -> WindowShape {
    ///     .path(ShapePath {
    ///         $0.addEllipse(in: Rect(x: 0, y: 0, width: size.width, height: size.height))
    ///     })
    /// }
    /// ```
    ///
    /// An empty path hides the whole window.
    ///
    /// - Parameter path: The outline of the window.
    case path(ShapePath)

    /// The opaque parts of a PNG image, stretched over the content area.
    ///
    /// The image is cut in nine parts by `insets`: the corners keep their size, the top and bottom edges stretch
    /// horizontally, the left and right edges vertically, and the centre both ways. With ``EdgeInsets/zero``, the whole
    /// image stretches. A pixel is inside the window wherever the image isn't completely transparent; partly
    /// transparent pixels make soft edges.
    ///
    /// ```swift
    /// let mask = try Data(contentsOf: Bundle.module.url(forResource: "Mask", withExtension: "png")!)
    ///
    /// override func shape(for size: Size) -> WindowShape {
    ///     .image(png: mask, scale: 2, insets: EdgeInsets(all: 24))
    /// }
    /// ```
    ///
    /// Bytes that aren't a PNG image are reported in the log, and the window stays rectangular.
    ///
    /// - Parameters:
    ///   - png: The bytes of a PNG image with an alpha channel.
    ///   - scale: The number of the image's pixels in a point: 2 for an image drawn for screens of twice the density,
    /// as macOS's are. It must be greater than zero. The default is 1.
    ///   - insets: How much of each edge of the image keeps its size, in points. They can't be negative. The default is
    ///     ``EdgeInsets/zero``.
    case image(png: Data, scale: Double = 1, insets: EdgeInsets = .zero)

    /// What makes the shape impossible to draw, in words, or `nil` if it can be drawn.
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

/// An outline made of lines and curves, which gives a window a ``WindowShape/path(_:)`` shape.
///
/// The coordinates are points in the window's content area, measured from its top-left corner, with `y` growing
/// downwards, as in the page's CSS. A path is made of subpaths, each started by ``move(to:)``:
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
/// A line or a curve added before any ``move(to:)`` starts at the top-left corner, `(0, 0)`.
public struct ShapePath: Sendable, Hashable {
    /// One step of a path.
    enum Element: Sendable, Hashable {
        /// Starts a subpath at the point.
        case move(Point)
        /// A straight line to the point.
        case line(Point)
        /// A quadratic Bézier curve to the point.
        case quadCurve(Point, control: Point)
        /// A cubic Bézier curve to the point.
        case curve(Point, control1: Point, control2: Point)
        /// A straight line back to the start of the subpath, which ends it.
        case close
    }

    /// The steps of the path, in order.
    private(set) var elements: [Element] = []

    /// A Boolean value that indicates whether the path has nothing in it.
    public var isEmpty: Bool {
        elements.isEmpty
    }

    /// Creates an empty path.
    public init() {
    }

    /// Creates a path drawn by a closure.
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
    /// - Parameter draw: A closure that adds the path's lines and curves.
    public init(_ draw: (inout ShapePath) -> Void) {
        draw(&self)
    }

    /// Starts a new subpath at a point.
    ///
    /// - Parameter point: Where the subpath starts.
    public mutating func move(to point: Point) {
        elements.append(.move(point))
    }

    /// Adds a straight line from the current point to another.
    ///
    /// - Parameter point: Where the line ends.
    public mutating func addLine(to point: Point) {
        startIfNeeded()
        elements.append(.line(point))
    }

    /// Adds a quadratic Bézier curve from the current point to another.
    ///
    /// - Parameters:
    ///   - point: Where the curve ends.
    ///   - control: The curve's control point.
    public mutating func addQuadCurve(to point: Point, control: Point) {
        startIfNeeded()
        elements.append(.quadCurve(point, control: control))
    }

    /// Adds a cubic Bézier curve from the current point to another.
    ///
    /// - Parameters:
    ///   - point: Where the curve ends.
    ///   - control1: The control point next to the start.
    ///   - control2: The control point next to the end.
    public mutating func addCurve(to point: Point, control1: Point, control2: Point) {
        startIfNeeded()
        elements.append(.curve(point, control1: control1, control2: control2))
    }

    /// Closes the current subpath with a straight line back to its start.
    ///
    /// Nothing happens if no subpath was started.
    public mutating func closeSubpath() {
        guard !elements.isEmpty else {
            return
        }
        elements.append(.close)
    }

    /// Adds a rectangle as a closed subpath, drawn clockwise from its top-left corner.
    ///
    /// - Parameter rect: The rectangle.
    public mutating func addRect(_ rect: Rect) {
        move(to: Point(x: rect.minX, y: rect.minY))
        addLine(to: Point(x: rect.maxX, y: rect.minY))
        addLine(to: Point(x: rect.maxX, y: rect.maxY))
        addLine(to: Point(x: rect.minX, y: rect.maxY))
        closeSubpath()
    }

    /// Adds the ellipse that fits in a rectangle as a closed subpath, drawn clockwise from its rightmost point.
    ///
    /// The ellipse is made of four cubic Bézier curves, which differ from a true ellipse by less than 0.03% of its
    /// radii.
    ///
    /// - Parameter rect: The rectangle that the ellipse fits in.
    public mutating func addEllipse(in rect: Rect) {
        // The distance of the control points from the ends of each quarter, as a fraction of the radius.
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

    /// Starts a subpath at the top-left corner if none was started, so that a line or a curve has a point to start
    /// from.
    private mutating func startIfNeeded() {
        if elements.isEmpty {
            elements.append(.move(Point(x: 0, y: 0)))
        }
    }

    /// Whether every coordinate of the path is a finite number.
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
