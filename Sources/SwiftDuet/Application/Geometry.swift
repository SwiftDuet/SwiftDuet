/// A width and a height, in points.
public struct Size: Sendable, Hashable {
    /// The width, in points.
    public var width: Double
    /// The height, in points.
    public var height: Double

    /// Creates a size with the given width and height.
    ///
    /// - Parameters:
    ///   - width: The width, in points.
    ///   - height: The height, in points.
    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

/// A position on the screen, in points.
///
/// Positions are measured from the top-left corner of the main screen, with `y` growing downwards. With several
/// screens, coordinates can be negative.
public struct Point: Sendable, Hashable {
    /// The horizontal coordinate, in points from the left edge of the main screen.
    public var x: Double
    /// The vertical coordinate, in points from the top edge of the main screen.
    public var y: Double

    /// Creates a point with the given coordinates.
    ///
    /// - Parameters:
    ///   - x: The horizontal coordinate, in points from the left edge of the main screen.
    ///   - y: The vertical coordinate, in points from the top edge of the main screen.
    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// A rectangle, in points, with `y` growing downwards.
///
/// SwiftDuet measures rectangles from a top-left corner: on the screen, like ``Point``, from the top-left corner of the
/// main screen; in a ``ShapePath``, from the top-left corner of the window's content area.
public struct Rect: Sendable, Hashable {
    /// The top-left corner.
    public var origin: Point
    /// The width and the height.
    public var size: Size

    /// The left edge.
    public var minX: Double {
        origin.x
    }

    /// The top edge.
    public var minY: Double {
        origin.y
    }

    /// The right edge.
    public var maxX: Double {
        origin.x + size.width
    }

    /// The bottom edge.
    public var maxY: Double {
        origin.y + size.height
    }

    /// Creates a rectangle with the given top-left corner and size.
    ///
    /// - Parameters:
    ///   - origin: The top-left corner.
    ///   - size: The width and the height.
    public init(origin: Point, size: Size) {
        self.origin = origin
        self.size = size
    }

    /// Creates a rectangle with the given top-left corner, width and height.
    ///
    /// ```swift
    /// let whole = Rect(x: 0, y: 0, width: size.width, height: size.height)
    /// ```
    ///
    /// - Parameters:
    ///   - x: The left edge.
    ///   - y: The top edge.
    ///   - width: The width.
    ///   - height: The height.
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.init(origin: Point(x: x, y: y), size: Size(width: width, height: height))
    }
}

/// The distances from the edges of a rectangle inwards, in points.
///
/// A ``WindowShape/image(png:scale:insets:)`` uses them to say how much of each edge of its image keeps its size when
/// the image is stretched over the window.
public struct EdgeInsets: Sendable, Hashable {
    /// No inset on any edge.
    public static let zero = EdgeInsets(top: 0, left: 0, bottom: 0, right: 0)

    /// The distance from the top edge, in points.
    public var top: Double
    /// The distance from the left edge, in points.
    public var left: Double
    /// The distance from the bottom edge, in points.
    public var bottom: Double
    /// The distance from the right edge, in points.
    public var right: Double

    /// Creates insets with a distance for each edge.
    ///
    /// - Parameters:
    ///   - top: The distance from the top edge, in points.
    ///   - left: The distance from the left edge, in points.
    ///   - bottom: The distance from the bottom edge, in points.
    ///   - right: The distance from the right edge, in points.
    public init(top: Double, left: Double, bottom: Double, right: Double) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }

    /// Creates insets with the same distance for every edge.
    ///
    /// - Parameter all: The distance from each edge, in points.
    public init(all: Double) {
        self.init(top: all, left: all, bottom: all, right: all)
    }
}
