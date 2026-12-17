// MARK: - WindowPosition

/// Where a window appears when it's attached: cascaded from the last window, in a corner or on a side of the screen,
/// beside another window, or at a point.
///
/// Give a position to the window's initializer. Without one, windows are cascaded, so they never appear on top of each
/// other:
///
/// ```swift
/// super.init(title: "Log", position: .bottomRight)
/// super.init(title: "Tools", position: .beside(mainWindow, .rightTop))
/// super.init(title: "Notes", position: .topLeft(margin: 40))
/// ```
///
/// The corners and sides are those of the screen's visible area, without the menu bar and the Dock, 20 points in from
/// its edges unless a margin is given. A window that would leave the visible area is moved back into it, except at a
/// ``point(_:)``. When a window is sized to fit its page, it's placed again with its new size.
///
/// The position only says where the window appears. Afterwards, ``Window/position`` is the window's current top-left
/// corner, and a window attached again appears where it was.
///
/// - Note: Some platforms, such as Linux with Wayland, don't let applications choose where their windows are. There,
/// the position is ignored.
public struct WindowPosition: Sendable {
    /// Which side of another window a window is placed on, and how the two are aligned along that side.
    ///
    /// On the left and the right, the windows' tops, middles or bottoms are aligned; above and below, their left edges,
    /// centres or right edges.
    public enum Side: Sendable, Hashable {
        /// To the left, with the tops aligned.
        case leftTop
        /// To the left, with the middles aligned.
        case leftMiddle
        /// To the left, with the bottoms aligned.
        case leftBottom
        /// To the right, with the tops aligned.
        case rightTop
        /// To the right, with the middles aligned.
        case rightMiddle
        /// To the right, with the bottoms aligned.
        case rightBottom
        /// Above, with the left edges aligned.
        case aboveLeft
        /// Above, with the centres aligned.
        case aboveCenter
        /// Above, with the right edges aligned.
        case aboveRight
        /// Below, with the left edges aligned.
        case belowLeft
        /// Below, with the centres aligned.
        case belowCenter
        /// Below, with the right edges aligned.
        case belowRight
    }

    /// Where a window goes along one axis of the screen.
    enum Alignment: Hashable {
        /// At the left or top edge.
        case start
        /// In the middle.
        case center
        /// At the right or bottom edge.
        case end
    }

    /// What the position is.
    enum Kind {
        /// Down and to the right of the last attached window, or centred if there's none.
        case cascade
        /// In the screen's visible area, aligned on each axis, `margin` points in from its edges.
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

    /// How far each cascaded window is from the last one, in points, along each axis.
    static let cascadeOffset = 24.0

    // MARK: Positions

    /// Down and to the right of the last attached window, so that windows don't appear on top of each other.
    ///
    /// The first window is centred. A window that would leave the screen's visible area starts again at its top-left
    /// corner. It's the position a window gets when none is given.
    public static let cascade = WindowPosition(kind: .cascade)

    /// The centre of the screen's visible area.
    public static let center = WindowPosition(kind: .screen(horizontal: .center, vertical: .center, margin: 0))

    /// The top-left corner of the screen's visible area, 20 points in from its edges.
    public static let topLeft = topLeft(margin: defaultMargin)

    /// The middle of the top of the screen's visible area, 20 points in from its edge.
    public static let top = top(margin: defaultMargin)

    /// The top-right corner of the screen's visible area, 20 points in from its edges.
    public static let topRight = topRight(margin: defaultMargin)

    /// The middle of the left side of the screen's visible area, 20 points in from its edge.
    public static let left = left(margin: defaultMargin)

    /// The middle of the right side of the screen's visible area, 20 points in from its edge.
    public static let right = right(margin: defaultMargin)

    /// The bottom-left corner of the screen's visible area, 20 points in from its edges.
    public static let bottomLeft = bottomLeft(margin: defaultMargin)

    /// The middle of the bottom of the screen's visible area, 20 points in from its edge.
    public static let bottom = bottom(margin: defaultMargin)

    /// The bottom-right corner of the screen's visible area, 20 points in from its edges.
    public static let bottomRight = bottomRight(margin: defaultMargin)

    /// What the position is.
    let kind: Kind

    /// The point of a ``point(_:)`` position, or `nil` for the others.
    var point: Point? {
        switch kind {
        case let .point(point):
            point
        default:
            nil
        }
    }

    /// Creates a position of the given kind.
    private init(kind: Kind) {
        self.kind = kind
    }

    /// The top-left corner of the screen's visible area, with the given margin.
    ///
    /// - Parameter margin: The distance from the left and top edges of the visible area, in points.
    /// - Returns: The position.
    public static func topLeft(margin: Double) -> WindowPosition {
        .init(kind: .screen(horizontal: .start, vertical: .start, margin: margin))
    }

    /// The middle of the top of the screen's visible area, with the given margin.
    ///
    /// - Parameter margin: The distance from the top edge of the visible area, in points.
    /// - Returns: The position.
    public static func top(margin: Double) -> WindowPosition {
        .init(kind: .screen(horizontal: .center, vertical: .start, margin: margin))
    }

    /// The top-right corner of the screen's visible area, with the given margin.
    ///
    /// - Parameter margin: The distance from the right and top edges of the visible area, in points.
    /// - Returns: The position.
    public static func topRight(margin: Double) -> WindowPosition {
        .init(kind: .screen(horizontal: .end, vertical: .start, margin: margin))
    }

    /// The middle of the left side of the screen's visible area, with the given margin.
    ///
    /// - Parameter margin: The distance from the left edge of the visible area, in points.
    /// - Returns: The position.
    public static func left(margin: Double) -> WindowPosition {
        .init(kind: .screen(horizontal: .start, vertical: .center, margin: margin))
    }

    /// The middle of the right side of the screen's visible area, with the given margin.
    ///
    /// - Parameter margin: The distance from the right edge of the visible area, in points.
    /// - Returns: The position.
    public static func right(margin: Double) -> WindowPosition {
        .init(kind: .screen(horizontal: .end, vertical: .center, margin: margin))
    }

    /// The bottom-left corner of the screen's visible area, with the given margin.
    ///
    /// - Parameter margin: The distance from the left and bottom edges of the visible area, in points.
    /// - Returns: The position.
    public static func bottomLeft(margin: Double) -> WindowPosition {
        .init(kind: .screen(horizontal: .start, vertical: .end, margin: margin))
    }

    /// The middle of the bottom of the screen's visible area, with the given margin.
    ///
    /// - Parameter margin: The distance from the bottom edge of the visible area, in points.
    /// - Returns: The position.
    public static func bottom(margin: Double) -> WindowPosition {
        .init(kind: .screen(horizontal: .center, vertical: .end, margin: margin))
    }

    /// The bottom-right corner of the screen's visible area, with the given margin.
    ///
    /// - Parameter margin: The distance from the right and bottom edges of the visible area, in points.
    /// - Returns: The position.
    public static func bottomRight(margin: Double) -> WindowPosition {
        .init(kind: .screen(horizontal: .end, vertical: .end, margin: margin))
    }

    /// Beside another window, on the given side.
    ///
    /// The other window must be attached first; placing a window beside one that isn't attached is a programming error,
    /// after which the window is centred. The position is worked out from the other window's frame at that moment, and
    /// the window doesn't follow it afterwards. The position doesn't keep the other window alive: if it's released
    /// before the window is attached, the window is cascaded, as it is without a position.
    ///
    /// ```swift
    /// super.init(title: "Tools", position: .beside(mainWindow, .rightTop))
    /// ```
    ///
    /// - Parameters:
    ///   - window: The window to place this one beside.
    ///   - side: The side of `window` to place this one on.
    ///   - spacing: The distance between the two windows' frames, in points.
    /// - Returns: The position.
    public static func beside(_ window: Window, _ side: Side, spacing: Double = 8) -> WindowPosition {
        .init(kind: .beside(WeakWindow(window: window), side, spacing: spacing))
    }

    /// With the window's top-left corner, including its frame, at the given point.
    ///
    /// The point is measured from the top-left corner of the main screen, with `y` growing downwards. It's used as it
    /// is, even if the window then leaves the screen.
    ///
    /// - Parameter point: The position of the window's top-left corner.
    /// - Returns: The position.
    public static func point(_ point: Point) -> WindowPosition {
        .init(kind: .point(point))
    }

    // MARK: Placing

    /// The point where the top-left corner of a window's frame goes.
    ///
    /// - Parameters:
    ///   - size: The size of the window's frame.
    ///   - screen: The visible area of the screen.
    ///   - reference: The frame of the window to place it beside, or of the last attached window for a cascade;
    ///     `nil` if there's none, which centres the window.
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

    /// The point where the top-left corner of a window of `size` goes to be on a side of `reference`, `spacing` points
    /// away from it, before it's kept on the screen.
    private static func origin(of size: Size, beside reference: Rect, on side: Side, spacing: Double) -> Point {
        let left = reference.origin.x - spacing - size.width
        let right = reference.maxX + spacing
        let above = reference.origin.y - spacing - size.height
        let below = reference.maxY + spacing
        // Where the window starts along the side, when aligned with the start, the middle or the end of the other.
        let top = reference.origin.y
        let middle = reference.origin.y + (reference.size.height - size.height) / 2
        let bottom = reference.maxY - size.height
        let leftEdge = reference.origin.x
        let centre = reference.origin.x + (reference.size.width - size.width) / 2
        let rightEdge = reference.maxX - size.width
        return switch side {
        case .leftTop: Point(x: left, y: top)
        case .leftMiddle: Point(x: left, y: middle)
        case .leftBottom: Point(x: left, y: bottom)
        case .rightTop: Point(x: right, y: top)
        case .rightMiddle: Point(x: right, y: middle)
        case .rightBottom: Point(x: right, y: bottom)
        case .aboveLeft: Point(x: leftEdge, y: above)
        case .aboveCenter: Point(x: centre, y: above)
        case .aboveRight: Point(x: rightEdge, y: above)
        case .belowLeft: Point(x: leftEdge, y: below)
        case .belowCenter: Point(x: centre, y: below)
        case .belowRight: Point(x: rightEdge, y: below)
        }
    }

    /// Where a window of `length` starts along an axis that starts at `start` and spans `span`.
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

    /// Moves `origin` so that a window of `size` stays inside `screen`, keeping its top-left corner visible when it's
    /// larger than the screen.
    private static func clamp(_ origin: Point, size: Size, in screen: Rect) -> Point {
        .init(
            x: max(screen.origin.x, min(origin.x, screen.maxX - size.width)),
            y: max(screen.origin.y, min(origin.y, screen.maxY - size.height))
        )
    }
}
