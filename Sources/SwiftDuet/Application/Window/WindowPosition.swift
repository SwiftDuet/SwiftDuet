// MARK: - WindowPosition

/// Initial screen placement for a window upon attachment: cascaded from the last window, aligned to a screen corner or
/// edge, positioned beside another window, or placed at an explicit point.
///
/// Pass a position to the window initializer; defaults to cascading so new windows do not stack directly on top of one
/// another:
///
/// ```swift
/// super.init(title: "Log", position: .bottomRight)
/// super.init(title: "Tools", position: .beside(mainWindow, .rightTop))
/// super.init(title: "Notes", position: .topLeft(margin: 40))
/// ```
///
/// Screen edge and corner presets measure inside the visible screen work area (excluding the menu bar and Dock) with a
/// 20-point default margin and clamp windows inside the screen (unlike explicit ``point(_:)`` coordinates). Windows
/// auto-sized to fit their page are repositioned once fitted.
///
/// This controls only initial attachment; afterwards ``Window/position`` tracks live movement and re-attaching restores
/// the previous coordinate.
///
/// - Note: Ignored on platforms such as Linux Wayland that forbid applications from setting window coordinates.
public struct WindowPosition: Sendable {
    /// Edge and alignment for positioning one window beside another.
    ///
    /// Left/right placements align top, middle, or bottom edges; above/below placements align left, center, or right
    /// edges.
    public enum Side: Sendable, Hashable {
        /// Left of the reference window, aligned along the top edges.
        case leftTop
        /// Left of the reference window, vertically centered.
        case leftMiddle
        /// Left of the reference window, aligned along the bottom edges.
        case leftBottom
        /// Right of the reference window, aligned along the top edges.
        case rightTop
        /// Right of the reference window, vertically centered.
        case rightMiddle
        /// Right of the reference window, aligned along the bottom edges.
        case rightBottom
        /// Above the reference window, aligned along the left edges.
        case aboveLeft
        /// Above the reference window, horizontally centered.
        case aboveCenter
        /// Above the reference window, aligned along the right edges.
        case aboveRight
        /// Below the reference window, aligned along the left edges.
        case belowLeft
        /// Below the reference window, horizontally centered.
        case belowCenter
        /// Below the reference window, aligned along the right edges.
        case belowRight
    }

    /// Alignment along a single screen axis.
    enum Alignment: Hashable {
        /// Flush with the leading/top edge (plus margin).
        case start
        /// Centered along the axis.
        case center
        /// Flush with the trailing/bottom edge (minus margin).
        case end
    }

    /// Backing placement strategy.
    enum Kind {
        /// Offset down and right from the previously attached window, or centered if none exists.
        case cascade
        /// Aligned within the screen's visible work area inset by `margin`.
        case screen(horizontal: Alignment, vertical: Alignment, margin: Double)
        /// Beside another window, `spacing` points away from it, which the position doesn't keep alive.
        case beside(WeakWindow, Side, spacing: Double)
        /// With the window's top-left corner at a point.
        case point(Point)
    }

    /// A window that a position refers to without keeping it alive, so that a window placed beside another, which may
    /// keep it, doesn't keep the other.
    struct WeakWindow: Sendable {
        /// The window, or `nil` once it's released.
        weak var window: Window?
    }

    /// The margin from the edges of the screen when none is given, in points.
    static let defaultMargin = 20.0

    /// Horizontal and vertical cascade offset in points.
    static let cascadeOffset = 24.0

    // MARK: Positions

    /// Offsets down and right from the most recently attached window so windows do not overlap (the default).
    ///
    /// The first window centers on screen, and cascading wraps back to the top-left corner if a window would extend
    /// past the visible work area.
    public static let cascade = WindowPosition(kind: .cascade)

    /// Centered within the screen's visible work area.
    public static let center = WindowPosition(kind: .screen(horizontal: .center, vertical: .center, margin: 0))

    /// Top-left corner of the screen's visible work area, inset by 20 points.
    public static let topLeft = topLeft(margin: defaultMargin)

    /// Top-center edge of the screen's visible work area, inset by 20 points.
    public static let top = top(margin: defaultMargin)

    /// Top-right corner of the screen's visible work area, inset by 20 points.
    public static let topRight = topRight(margin: defaultMargin)

    /// Left-center edge of the screen's visible work area, inset by 20 points.
    public static let left = left(margin: defaultMargin)

    /// Right-center edge of the screen's visible work area, inset by 20 points.
    public static let right = right(margin: defaultMargin)

    /// Bottom-left corner of the screen's visible work area, inset by 20 points.
    public static let bottomLeft = bottomLeft(margin: defaultMargin)

    /// Bottom-center edge of the screen's visible work area, inset by 20 points.
    public static let bottom = bottom(margin: defaultMargin)

    /// Bottom-right corner of the screen's visible work area, inset by 20 points.
    public static let bottomRight = bottomRight(margin: defaultMargin)

    /// Placement strategy kind.
    let kind: Kind

    /// Explicit coordinate for ``point(_:)`` positions, or `nil` for computed placements.
    var point: Point? {
        switch kind {
        case let .point(point):
            point
        default:
            nil
        }
    }

    /// Wraps a placement kind.
    private init(kind: Kind) {
        self.kind = kind
    }

    /// Top-left corner of the screen's visible work area with a custom margin.
    ///
    /// - Parameter margin: Distance in points from the left and top edges of the visible work area.
    /// - Returns: The computed position.
    public static func topLeft(margin: Double) -> WindowPosition {
        .init(kind: .screen(horizontal: .start, vertical: .start, margin: margin))
    }

    /// Top-center edge of the screen's visible work area with a custom margin.
    ///
    /// - Parameter margin: Distance in points from the top edge of the visible work area.
    /// - Returns: The computed position.
    public static func top(margin: Double) -> WindowPosition {
        .init(kind: .screen(horizontal: .center, vertical: .start, margin: margin))
    }

    /// Top-right corner of the screen's visible work area with a custom margin.
    ///
    /// - Parameter margin: Distance in points from the right and top edges of the visible work area.
    /// - Returns: The computed position.
    public static func topRight(margin: Double) -> WindowPosition {
        .init(kind: .screen(horizontal: .end, vertical: .start, margin: margin))
    }

    /// Left-center edge of the screen's visible work area with a custom margin.
    ///
    /// - Parameter margin: Distance in points from the left edge of the visible work area.
    /// - Returns: The computed position.
    public static func left(margin: Double) -> WindowPosition {
        .init(kind: .screen(horizontal: .start, vertical: .center, margin: margin))
    }

    /// Right-center edge of the screen's visible work area with a custom margin.
    ///
    /// - Parameter margin: Distance in points from the right edge of the visible work area.
    /// - Returns: The computed position.
    public static func right(margin: Double) -> WindowPosition {
        .init(kind: .screen(horizontal: .end, vertical: .center, margin: margin))
    }

    /// Bottom-left corner of the screen's visible work area with a custom margin.
    ///
    /// - Parameter margin: Distance in points from the left and bottom edges of the visible work area.
    /// - Returns: The computed position.
    public static func bottomLeft(margin: Double) -> WindowPosition {
        .init(kind: .screen(horizontal: .start, vertical: .end, margin: margin))
    }

    /// Bottom-center edge of the screen's visible work area with a custom margin.
    ///
    /// - Parameter margin: Distance in points from the bottom edge of the visible work area.
    /// - Returns: The computed position.
    public static func bottom(margin: Double) -> WindowPosition {
        .init(kind: .screen(horizontal: .center, vertical: .end, margin: margin))
    }

    /// Bottom-right corner of the screen's visible work area with a custom margin.
    ///
    /// - Parameter margin: Distance in points from the right and bottom edges of the visible work area.
    /// - Returns: The computed position.
    public static func bottomRight(margin: Double) -> WindowPosition {
        .init(kind: .screen(horizontal: .end, vertical: .end, margin: margin))
    }

    /// Positions the window beside `window` along `side`.
    ///
    /// The other window must be attached first; placing a window beside one that isn't attached is a programming error,
    /// after which the window is centered. The position is worked out from the other window's frame at that moment, and
    /// the window doesn't follow it afterwards. The position doesn't keep the other window alive: if it's released
    /// before the window is attached, the window is cascaded, as it is without a position.
    ///
    /// ```swift
    /// super.init(title: "Tools", position: .beside(mainWindow, .rightTop))
    /// ```
    ///
    /// - Parameters:
    ///   - window: Attached reference window.
    ///   - side: Side and alignment relative to `window`.
    ///   - spacing: Gap between the two window frames in points (default `8`).
    /// - Returns: The computed position.
    public static func beside(_ window: Window, _ side: Side, spacing: Double = 8) -> WindowPosition {
        .init(kind: .beside(WeakWindow(window: window), side, spacing: spacing))
    }

    /// Places the window's top-left frame origin at `point` without clamping to screen bounds.
    ///
    /// Coordinates are in points from the top-left corner of the main screen (`y` increasing downwards).
    ///
    /// - Parameter point: Exact top-left frame origin.
    /// - Returns: The fixed-point position.
    public static func point(_ point: Point) -> WindowPosition {
        .init(kind: .point(point))
    }

    // MARK: Placing

    /// Resolves the top-left frame origin for a window of `size` inside `screen`.
    ///
    /// - Parameters:
    ///   - size: Total window frame dimensions.
    ///   - screen: Visible work area of the target screen.
    ///   - reference: Frame of the anchor window (for `.beside`) or previous window (for `.cascade`), or `nil` to
    /// center.
    func origin(of size: Size, in screen: Rect, reference: Rect?) -> Point {
        switch kind {
        case .cascade:
            guard let reference else {
                return Self.center.origin(of: size, in: screen, reference: nil)
            }
            let origin = Point(x: reference.origin.x + Self.cascadeOffset, y: reference.origin.y + Self.cascadeOffset)
            if origin.x + size.width > screen.maxX || origin.y + size.height > screen.maxY {
                return Self.topLeft.origin(of: size, in: screen, reference: nil)
            }
            return Self.clamp(origin, size: size, in: screen)
        case let .screen(horizontal, vertical, margin):
            let origin = Point(
                x: Self.coordinate(
                    horizontal,
                    length: size.width,
                    start: screen.origin.x,
                    span: screen.size.width,
                    margin
                ),
                y: Self.coordinate(
                    vertical,
                    length: size.height,
                    start: screen.origin.y,
                    span: screen.size.height,
                    margin
                )
            )
            return Self.clamp(origin, size: size, in: screen)
        case let .beside(_, side, spacing):
            guard let reference else {
                return Self.center.origin(of: size, in: screen, reference: nil)
            }
            return Self.clamp(
                Self.origin(of: size, beside: reference, on: side, spacing: spacing),
                size: size,
                in: screen
            )
        case let .point(point):
            return point
        }
    }

    /// Computes the unclamped origin for a window of `size` positioned `spacing` points away from `reference` on
    /// `side`.
    private static func origin(of size: Size, beside reference: Rect, on side: Side, spacing: Double) -> Point {
        let left = reference.origin.x - spacing - size.width
        let right = reference.maxX + spacing
        let above = reference.origin.y - spacing - size.height
        let below = reference.maxY + spacing
        // Alignment offsets along the shared edge (start, middle, end).
        let top = reference.origin.y
        let middle = reference.origin.y + (reference.size.height - size.height) / 2
        let bottom = reference.maxY - size.height
        let leftEdge = reference.origin.x
        let center = reference.origin.x + (reference.size.width - size.width) / 2
        let rightEdge = reference.maxX - size.width
        return switch side {
        case .leftTop: Point(x: left, y: top)
        case .leftMiddle: Point(x: left, y: middle)
        case .leftBottom: Point(x: left, y: bottom)
        case .rightTop: Point(x: right, y: top)
        case .rightMiddle: Point(x: right, y: middle)
        case .rightBottom: Point(x: right, y: bottom)
        case .aboveLeft: Point(x: leftEdge, y: above)
        case .aboveCenter: Point(x: center, y: above)
        case .aboveRight: Point(x: rightEdge, y: above)
        case .belowLeft: Point(x: leftEdge, y: below)
        case .belowCenter: Point(x: center, y: below)
        case .belowRight: Point(x: rightEdge, y: below)
        }
    }

    /// Resolves a window coordinate along a single axis starting at `start` with extent `span`.
    private static func coordinate(
        _ alignment: Alignment,
        length: Double,
        start: Double,
        span: Double,
        _ margin: Double
    ) -> Double {
        switch alignment {
        case .start: start + margin
        case .center: start + (span - length) / 2
        case .end: start + span - length - margin
        }
    }

    /// Clamps `origin` so a window of `size` stays inside `screen`, keeping the top-left corner inside even if the
    /// window exceeds the screen size.
    private static func clamp(_ origin: Point, size: Size, in screen: Rect) -> Point {
        .init(
            x: max(screen.origin.x, min(origin.x, screen.maxX - size.width)),
            y: max(screen.origin.y, min(origin.y, screen.maxY - size.height))
        )
    }
}
