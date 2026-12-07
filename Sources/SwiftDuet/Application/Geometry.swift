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

/// A rectangle on the screen, in points, measured like ``Point``: from the top-left corner of the main screen, with
/// `y` growing downwards.
struct Rect: Hashable {
    /// The top-left corner.
    var origin: Point
    /// The width and the height.
    var size: Size

    /// The right edge.
    var maxX: Double {
        origin.x + size.width
    }

    /// The bottom edge.
    var maxY: Double {
        origin.y + size.height
    }
}
