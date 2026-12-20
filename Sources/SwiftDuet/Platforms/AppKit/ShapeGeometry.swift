import CoreGraphics
import Foundation
import ImageIO

// MARK: - ShapePath + CoreGraphics

extension ShapePath {
    /// Converts this path to a `CGPath`, transforming each point by `transform`.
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
    /// Equivalent Core Graphics `CGPoint`.
    var cgPoint: CGPoint {
        .init(x: x, y: y)
    }
}

// MARK: - RoundedRectOutline

/// Computes an outline path matching Core Animation's rounded rectangle rendering for hit testing.
///
/// Because Core Animation does not expose a hit-testing path for layer corner curves, this enum replicates them:
/// quarter-circle arcs for ``WindowShape/CornerStyle/circular`` and Figma-style 60% corner smoothing (within a fraction
/// of a point of Apple's continuous curve) for ``WindowShape/CornerStyle/continuous``.
enum RoundedRectOutline {
    /// Fraction of each corner's quarter circle replaced by easing Bézier curves for continuous corners.
    static let smoothing = 0.6

    /// Builds a rounded rectangle path inside `rect`, clamping `radius` to half the shorter dimension just as Core
    /// Animation does.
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

    /// Builds a continuous-corner outline, reducing smoothing if needed so corners fit within half the shorter side.
    private static func continuousPath(in rect: CGRect, radius: Double, budget: Double) -> CGPath {
        var smoothing = smoothing
        var length = (1 + smoothing) * radius
        if length > budget {
            smoothing = max(0, min(smoothing, budget / radius - 1))
            length = min(length, budget)
        }
        let corner = Corner(radius: radius, smoothing: smoothing, length: length)
        // Clockwise from the top edge in top-left (y-down) coordinates: corner vertex, incoming tangent, outgoing
        // tangent.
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

    /// Precomputed dimensions for a single smoothed continuous corner (following Figma's smoothed-corner geometry).
    private struct Corner {
        /// Corner circle radius.
        let radius: Double
        /// Distance from the sharp corner along each edge where the curve begins.
        let length: Double
        /// Control point segment lengths along each straight edge.
        let a: Double, b: Double
        /// Parallel and perpendicular offsets where the easing Bézier meets the circular arc.
        let c: Double, d: Double

        /// Computes corner curve parameters for `radius`, `smoothing`, and edge `length`.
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

        /// Appends the corner at `point` to `path`: straight edge, entry Bézier, circular arc, and exit Bézier onto the
        /// outgoing edge.
        func add(to path: CGMutablePath, at point: CGPoint, incoming: CGVector, outgoing: CGVector) {
            /// Returns a point `along` back from `point` along the incoming edge and `across` along the outgoing edge.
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

/// Maps window coordinates to source image coordinates under Core Animation's 9-slice (`contentsCenter`) stretching.
enum NineSlice {
    /// Returns the source image coordinate (in points from top-left) drawn at `point` within a window of `size`.
    ///
    /// Edge insets stay unstretched unless the window is narrower/shorter than their sum, in which case they shrink
    /// proportionally while the centre stretches otherwise.
    static func imagePoint(of point: Point, in size: Size, image: Size, insets: EdgeInsets) -> Point {
        .init(
            x: map(point.x, across: size.width, image: image.width, start: insets.left, end: insets.right),
            y: map(point.y, across: size.height, image: image.height, start: insets.top, end: insets.bottom)
        )
    }

    /// Clamps `insets` to `image` bounds (leading/top clamped first, trailing/bottom clamped within remaining space).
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

    /// Maps a 1D window coordinate `value` across `length` to its corresponding source coordinate within `image`.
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

/// Decoded PNG image and per-pixel alpha channel for ``WindowShape/image(png:scale:insets:)``.
final class ShapeImage {
    /// Decoded Core Graphics image.
    let image: CGImage
    /// Per-pixel alpha channel stored row-major from top-left.
    private let alpha: [UInt8]

    /// Image width in pixels.
    var width: Int {
        image.width
    }

    /// Image height in pixels.
    var height: Int {
        image.height
    }

    /// Image size in points when drawn at `scale` pixels per point.
    func size(atScale scale: Double) -> Size {
        Size(width: Double(width) / scale, height: Double(height) / scale)
    }

    /// Decodes `png` into an image and alpha table, returning `nil` if the data is not a valid PNG.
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
            // CGContext stores rows top-down in memory when drawing into this buffer.
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else {
            return nil
        }
        self.image = image
        alpha = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
    }

    /// Returns the alpha value at `(x, y)` clamped within image bounds.
    func alpha(x: Int, y: Int) -> UInt8 {
        let column = min(max(x, 0), width - 1)
        let row = min(max(y, 0), height - 1)
        return alpha[row * width + column]
    }
}

// MARK: - ShapeHitTest

/// Determines which points inside a window's content area belong to its ``WindowShape`` so exterior clicks pass
/// through.
enum ShapeHitTest {
    /// Entire rectangular content area.
    case everywhere
    /// Interior of `CGPath` (top-left origin, non-zero winding rule).
    case path(CGPath)
    /// Non-transparent pixels of a 9-sliced shape image.
    case image(ShapeImage, scale: Double, insets: EdgeInsets, size: Size)

    /// Builds hit-test geometry for `shape` at `size`, using an already-decoded `image` when applicable.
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

    /// Whether `point` (in points from the content area's top-left corner) lies inside the shape.
    func contains(_ point: Point) -> Bool {
        switch self {
        case .everywhere:
            return true
        case let .path(path):
            return path.contains(point.cgPoint, using: .winding)
        case let .image(image, scale, insets, size):
            let imageSize = image.size(atScale: scale)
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
