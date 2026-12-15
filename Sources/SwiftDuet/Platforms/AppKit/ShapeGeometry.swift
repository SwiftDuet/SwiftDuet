import CoreGraphics
import Foundation
import ImageIO

// MARK: - ShapePath + CoreGraphics

extension ShapePath {
    /// The path as Core Graphics draws it, with each point transformed by `transform`.
    func cgPath(transform: CGAffineTransform = .identity) -> CGPath {
        let path = CGMutablePath()
        for element in elements {
            switch element {
            case let .move(point):
                path.move(to: point.cgPoint, transform: transform)
            case let .line(point):
                path.addLine(to: point.cgPoint, transform: transform)
            case let .quadCurve(point, control):
                path.addQuadCurve(to: point.cgPoint, control: control.cgPoint, transform: transform)
            case let .curve(point, control1, control2):
                path.addCurve(
                    to: point.cgPoint,
                    control1: control1.cgPoint,
                    control2: control2.cgPoint,
                    transform: transform
                )
            case .close:
                path.closeSubpath()
            }
        }
        return path
    }
}

extension Point {
    /// The point as Core Graphics measures it.
    var cgPoint: CGPoint {
        .init(x: x, y: y)
    }
}

// MARK: - RoundedRectOutline

/// The outline of a rounded rectangle, for working out which points it covers.
///
/// Core Animation draws a ``WindowShape/roundedRectangle(cornerRadius:style:)`` itself, with its own corner curves, but
/// it can't say which points the result covers. This outline is drawn the same way: quarter circles for
/// ``WindowShape/CornerStyle/circular`` corners, and, for ``WindowShape/CornerStyle/continuous`` ones, a quarter circle
/// whose ends are replaced by Bézier curves that ease into the straight edges, as Figma draws its smoothed corners.
/// With a smoothing of 60%, the one that Figma gives for Apple's curve, the two outlines differ by a fraction of a
/// point.
enum RoundedRectOutline {
    /// How much of each corner's quarter circle the continuous curve replaces with its easing curves.
    static let smoothing = 0.6

    /// The outline of a rectangle whose corners have the given radius and curve. The radius is kept within half the
    /// shorter side, as Core Animation keeps it.
    static func path(in rect: CGRect, radius: Double, style: WindowShape.CornerStyle) -> CGPath {
        let budget = min(rect.width, rect.height) / 2
        let radius = min(max(radius, 0), budget)
        guard radius > 0 else {
            return .init(rect: rect, transform: nil)
        }
        switch style {
        case .circular:
            return .init(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        case .continuous:
            return continuousPath(in: rect, radius: radius, budget: budget)
        }
    }

    /// The outline with continuous corners. Where a corner's curve would be longer than half the shorter side, the
    /// smoothing is reduced until it fits.
    private static func continuousPath(in rect: CGRect, radius: Double, budget: Double) -> CGPath {
        var smoothing = smoothing
        var length = (1 + smoothing) * radius
        if length > budget {
            smoothing = max(0, min(smoothing, budget / radius - 1))
            length = min(length, budget)
        }
        let corner = Corner(radius: radius, smoothing: smoothing, length: length)
        // Clockwise from the top edge, with y growing downwards: each corner and the directions of the edges that meet
        // there.
        let corners: [(point: CGPoint, incoming: CGVector, outgoing: CGVector)] = [
            (CGPoint(x: rect.maxX, y: rect.minY), CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: 1)),
            (CGPoint(x: rect.maxX, y: rect.maxY), CGVector(dx: 0, dy: 1), CGVector(dx: -1, dy: 0)),
            (CGPoint(x: rect.minX, y: rect.maxY), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: -1)),
            (CGPoint(x: rect.minX, y: rect.minY), CGVector(dx: 0, dy: -1), CGVector(dx: 1, dy: 0)),
        ]
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + length, y: rect.minY))
        for (point, incoming, outgoing) in corners {
            corner.add(to: path, at: point, incoming: incoming, outgoing: outgoing)
        }
        path.closeSubpath()
        return path
    }

    /// The measures of one continuous corner, as Figma works them out for its smoothed corners.
    private struct Corner {
        /// The corner's radius.
        let radius: Double
        /// How far from the corner the curve leaves each straight edge.
        let length: Double
        /// The lengths that place the control points of the easing curves along the edge.
        let a: Double, b: Double
        /// The offsets, along and across the edge, of the point where an easing curve meets the circle.
        let c: Double, d: Double

        /// Works out the measures of a corner with the given radius, smoothing and length along each edge.
        init(radius: Double, smoothing: Double, length: Double) {
            let degrees = Double.pi / 180
            let arcMeasure = 90 * (1 - smoothing)
            let arcSectionLength = sin(arcMeasure / 2 * degrees) * radius * 2.squareRoot()
            let angleAlpha = (90 - arcMeasure) / 2
            let p3ToP4Distance = radius * tan(angleAlpha / 2 * degrees)
            let angleBeta = 45 * smoothing
            c = p3ToP4Distance * cos(angleBeta * degrees)
            d = c * tan(angleBeta * degrees)
            b = max(0, (length - arcSectionLength - c - d) / 3)
            a = 2 * b
            self.radius = radius
            self.length = length
        }

        /// Adds the corner at `point` to `path`, which is at the end of the edge that runs along `incoming`: a straight
        /// line to where the curve starts, an easing curve, an arc of the circle, and an easing curve to the edge that
        /// runs along `outgoing`.
        func add(to path: CGMutablePath, at point: CGPoint, incoming: CGVector, outgoing: CGVector) {
            /// The point at `along` before the corner on the incoming edge's line, moved `across` along the outgoing
            /// one.
            func at(_ along: Double, _ across: Double) -> CGPoint {
                .init(
                    x: point.x - along * incoming.dx + across * outgoing.dx,
                    y: point.y - along * incoming.dy + across * outgoing.dy
                )
            }
            path.addLine(to: at(length, 0))
            let arcStart = at(length - a - b - c, d)
            path.addCurve(to: arcStart, control1: at(length - a, 0), control2: at(length - a - b, 0))
            let arcEnd = at(d, length - a - b - c)
            let centre = at(radius, radius)
            let start = atan2(arcStart.y - centre.y, arcStart.x - centre.x)
            var sweep = atan2(arcEnd.y - centre.y, arcEnd.x - centre.x) - start
            if sweep > .pi {
                sweep -= 2 * .pi
            }
            else if sweep < -.pi {
                sweep += 2 * .pi
            }
            path.addArc(
                center: centre,
                radius: radius,
                startAngle: start,
                endAngle: start + sweep,
                clockwise: sweep < 0
            )
            path.addCurve(to: at(0, length), control1: at(0, length - a - b), control2: at(0, length - a))
        }
    }
}

// MARK: - NineSlice

/// Where a point of the window falls in an image cut in nine parts and stretched over it, as Core Animation stretches a
/// layer's contents with `contentsCenter`.
enum NineSlice {
    /// The point of the image, in its points from its top-left corner, that is drawn at `point` of a window of `size`.
    ///
    /// The insets keep their size, unless the window is too small for them, where they shrink in proportion; what lies
    /// between them stretches.
    static func imagePoint(of point: Point, in size: Size, image: Size, insets: EdgeInsets) -> Point {
        .init(
            x: map(point.x, across: size.width, image: image.width, start: insets.left, end: insets.right),
            y: map(point.y, across: size.height, image: image.height, start: insets.top, end: insets.bottom)
        )
    }

    /// The insets kept within the image: the start first, then the end within what remains.
    static func clamped(_ insets: EdgeInsets, to image: Size) -> EdgeInsets {
        let left = min(insets.left, image.width)
        let top = min(insets.top, image.height)
        return .init(
            top: top,
            left: left,
            bottom: min(insets.bottom, image.height - top),
            right: min(insets.right, image.width - left)
        )
    }

    /// The coordinate of the image drawn at `value` along a side of the window `length` long, whose image side is
    /// `image` long with the given insets at its start and end.
    private static func map(
        _ value: Double,
        across length: Double,
        image: Double,
        start: Double,
        end: Double
    ) -> Double {
        let start = min(start, image)
        let end = min(end, image - start)
        guard length > 0 else {
            return 0
        }
        if start + end >= length {
            let factor = length / (start + end)
            return value < start * factor ? value / factor : image - (length - value) / factor
        }
        if value < start {
            return value
        }
        if value >= length - end {
            return image - (length - value)
        }
        return start + (value - start) * (image - start - end) / (length - start - end)
    }
}

// MARK: - ShapeImage

/// A PNG image of a ``WindowShape/image(png:scale:insets:)`` shape, decoded once, with the alpha of each pixel.
final class ShapeImage {
    /// The decoded image.
    let image: CGImage
    /// The alpha of each pixel, row by row from the top.
    private let alpha: [UInt8]

    /// The width, in pixels.
    var width: Int {
        image.width
    }

    /// The height, in pixels.
    var height: Int {
        image.height
    }

    /// Decodes a PNG image, or returns `nil` if the bytes aren't one.
    init?(png: Data) {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let type = CGImageSourceGetType(source), type as String == "public.png",
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width > 0, image.height > 0 else {
            return nil
        }
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            // A bitmap context keeps its top row first.
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else {
            return nil
        }
        self.image = image
        alpha = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
    }

    /// The alpha of the pixel at column `x` and row `y` from the top, both kept within the image.
    func alpha(x: Int, y: Int) -> UInt8 {
        let column = min(max(x, 0), width - 1)
        let row = min(max(y, 0), height - 1)
        return alpha[row * width + column]
    }
}

// MARK: - ShapeHitTest

/// Which points of the content area a shape covers, for letting clicks outside it through.
enum ShapeHitTest {
    /// The whole content area.
    case everywhere
    /// The inside of a path, in points from the content area's top-left corner, filled with the nonzero winding rule.
    case path(CGPath)
    /// The pixels of an image cut in nine parts that aren't completely transparent.
    case image(ShapeImage, scale: Double, insets: EdgeInsets, size: Size)

    /// The points that `shape` covers in a content area of `size`, with its image already decoded, if it has one.
    init(_ shape: WindowShape, size: Size, image: ShapeImage?) {
        let bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        switch shape {
        case .rectangle:
            self = .everywhere
        case let .roundedRectangle(radius, style):
            self = .path(RoundedRectOutline.path(in: bounds, radius: radius, style: style))
        case let .path(path):
            self = .path(path.cgPath())
        case let .image(_, scale, insets):
            guard let image else {
                self = .everywhere
                return
            }
            self = .image(image, scale: scale, insets: insets, size: size)
        }
    }

    /// Whether the shape covers `point`, in points from the content area's top-left corner.
    func contains(_ point: Point) -> Bool {
        switch self {
        case .everywhere:
            return true
        case let .path(path):
            return path.contains(point.cgPoint, using: .winding)
        case let .image(image, scale, insets, size):
            let imageSize = Size(width: Double(image.width) / scale, height: Double(image.height) / scale)
            let inImage = NineSlice.imagePoint(
                of: point,
                in: size,
                image: imageSize,
                insets: NineSlice.clamped(insets, to: imageSize)
            )
            return image
                .alpha(x: Int((inImage.x * scale).rounded(.down)), y: Int((inImage.y * scale).rounded(.down))) > 0
        }
    }
}
