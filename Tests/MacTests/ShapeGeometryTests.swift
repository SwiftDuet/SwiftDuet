@testable import SwiftDuet
import CoreGraphics
import Foundation
import ImageIO
import QuartzCore
import Testing
import UniformTypeIdentifiers

/// The geometry of windows' shapes on macOS: which points each shape covers, and whether Core Animation draws the same
/// shape that the hit test works out.
@MainActor
struct ShapeGeometryTests {
    // MARK: Rounded rectangles

    @Test func roundedRectanglesLeaveTheirCornersOut() {
        let size = Size(width: 200, height: 120)
        for style in [WindowShape.CornerStyle.circular, .continuous] {
            let test = ShapeHitTest(.roundedRectangle(cornerRadius: 30, style: style), size: size, image: nil)
            #expect(test.contains(Point(x: 100, y: 60)))
            #expect(test.contains(Point(x: 100, y: 1)))
            #expect(test.contains(Point(x: 1, y: 60)))
            for corner in [Point(x: 2, y: 2), Point(x: 198, y: 2), Point(x: 198, y: 118), Point(x: 2, y: 118)] {
                #expect(!test.contains(corner), "\(style) covers \(corner)")
            }
        }
    }

    @Test func aRadiusLargerThanHalfTheShorterSideMakesACapsule() {
        let test = ShapeHitTest(
            .roundedRectangle(cornerRadius: 500, style: .circular),
            size: Size(width: 200, height: 100),
            image: nil
        )
        #expect(test.contains(Point(x: 3, y: 50)))
        #expect(!test.contains(Point(x: 10, y: 10)))
        #expect(test.contains(Point(x: 100, y: 1)))
    }

    @Test func noRadiusIsTheWholeRectangle() {
        let test = ShapeHitTest(.roundedRectangle(cornerRadius: 0), size: Size(width: 200, height: 100), image: nil)
        #expect(test.contains(Point(x: 0.5, y: 0.5)))
        #expect(test.contains(Point(x: 199.5, y: 99.5)))
    }

    @Test func coreAnimationDrawsTheRoundedRectanglesThatTheHitTestCovers() throws {
        let size = Size(width: 200, height: 120)
        for style in [WindowShape.CornerStyle.circular, .continuous] {
            let layer = CALayer()
            layer.frame = CGRect(x: 0, y: 0, width: size.width, height: size.height)
            layer.backgroundColor = CGColor(gray: 0, alpha: 1)
            layer.cornerRadius = 40
            layer.cornerCurve = style == .continuous ? .continuous : .circular
            let test = ShapeHitTest(.roundedRectangle(cornerRadius: 40, style: style), size: size, image: nil)
            let alpha = try render(layer, size: size)
            // The pixels on the border, which Core Animation draws partly covered, aren't compared.
            #expect(disagreements(alpha, test, size: size) <= 8, "\(style)")
        }
    }

    @Test func coreAnimationDrawsContinuousCornersDifferentlyFromCircularOnes() throws {
        let size = Size(width: 200, height: 120)
        var renderings: [[UInt8]] = []
        for curve in [CALayerCornerCurve.circular, .continuous] {
            let layer = CALayer()
            layer.frame = CGRect(x: 0, y: 0, width: size.width, height: size.height)
            layer.backgroundColor = CGColor(gray: 0, alpha: 1)
            layer.cornerRadius = 40
            layer.cornerCurve = curve
            try renderings.append(render(layer, size: size))
        }
        #expect(renderings[0] != renderings[1])
    }

    // MARK: Paths

    @Test func pathsCoverTheirInsideMeasuredFromTheTop() {
        let size = Size(width: 100, height: 100)
        let triangle = ShapePath {
            $0.move(to: Point(x: 0, y: 0))
            $0.addLine(to: Point(x: 100, y: 0))
            $0.addLine(to: Point(x: 0, y: 100))
            $0.closeSubpath()
        }
        let test = ShapeHitTest(.path(triangle), size: size, image: nil)
        #expect(test.contains(Point(x: 10, y: 10)))
        #expect(!test.contains(Point(x: 90, y: 90)))
    }

    @Test func aSubpathInTheOppositeDirectionMakesAHole() {
        let size = Size(width: 100, height: 100)
        let ring = ShapePath {
            $0.addRect(Rect(x: 0, y: 0, width: 100, height: 100))
            $0.move(to: Point(x: 25, y: 25))
            $0.addLine(to: Point(x: 25, y: 75))
            $0.addLine(to: Point(x: 75, y: 75))
            $0.addLine(to: Point(x: 75, y: 25))
            $0.closeSubpath()
        }
        let test = ShapeHitTest(.path(ring), size: size, image: nil)
        #expect(test.contains(Point(x: 10, y: 10)))
        #expect(!test.contains(Point(x: 50, y: 50)))
    }

    @Test func coreAnimationDrawsTheFlippedPathWhereTheHitTestFindsIt() throws {
        let size = Size(width: 120, height: 80)
        let path = ShapePath {
            $0.move(to: Point(x: 0, y: 0))
            $0.addLine(to: Point(x: 120, y: 0))
            $0.addLine(to: Point(x: 0, y: 80))
            $0.closeSubpath()
        }
        let layer = CAShapeLayer()
        layer.frame = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        layer.fillColor = CGColor(gray: 0, alpha: 1)
        layer.path = path.cgPath(transform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height))
        let alpha = try render(layer, size: size)
        #expect(disagreements(alpha, ShapeHitTest(.path(path), size: size, image: nil), size: size) <= 4)
        // The triangle is at the top-left: drawn upside down, the disagreement would be most of the window.
        #expect(alpha[2 * Int(size.width) + 2] > 127)
    }

    @Test func ellipsesFitTheirRectangle() {
        let size = Size(width: 200, height: 100)
        let test = ShapeHitTest(
            .path(ShapePath { $0.addEllipse(in: Rect(x: 0, y: 0, width: 200, height: 100)) }),
            size: size,
            image: nil
        )
        #expect(test.contains(Point(x: 100, y: 50)))
        #expect(test.contains(Point(x: 2, y: 50)))
        #expect(test.contains(Point(x: 100, y: 98)))
        #expect(!test.contains(Point(x: 10, y: 10)))
    }

    // MARK: Images

    @Test func nineSlicesKeepTheirCornersAndStretchTheMiddle() {
        let image = Size(width: 30, height: 20)
        let insets = EdgeInsets(top: 4, left: 10, bottom: 6, right: 5)
        let size = Size(width: 300, height: 200)
        func point(_ x: Double, _ y: Double) -> Point {
            NineSlice.imagePoint(of: Point(x: x, y: y), in: size, image: image, insets: insets)
        }
        #expect(point(3, 2) == Point(x: 3, y: 2))
        #expect(point(298, 197) == Point(x: 28, y: 17))
        // The middle, 285 × 190 points, shows the image's 15 × 10.
        #expect(point(10 + 285 / 2, 4 + 190 / 2) == Point(x: 17.5, y: 9))
    }

    @Test func nineSlicesShrinkTheirCornersInAWindowTooSmallForThem() {
        let image = Size(width: 20, height: 20)
        let insets = EdgeInsets(all: 10)
        let point = NineSlice.imagePoint(
            of: Point(x: 2.5, y: 7.5),
            in: Size(width: 10, height: 10),
            image: image,
            insets: insets
        )
        #expect(point == Point(x: 5, y: 15))
    }

    @Test func insetsAreKeptWithinTheImage() {
        let clamped = NineSlice.clamped(
            EdgeInsets(top: 30, left: 8, bottom: 30, right: 8),
            to: Size(width: 10, height: 20)
        )
        #expect(clamped == EdgeInsets(top: 20, left: 8, bottom: 0, right: 2))
    }

    @Test func pngImagesAreDecodedWithTheirAlpha() throws {
        // Opaque on the left half of the top row only.
        let png = try makePNG(width: 4, height: 2) { x, y in x < 2 && y == 0 }
        let image = try #require(ShapeImage(png: png))
        #expect(image.width == 4)
        #expect(image.height == 2)
        #expect(image.alpha(x: 0, y: 0) == 255)
        #expect(image.alpha(x: 1, y: 0) == 255)
        #expect(image.alpha(x: 2, y: 0) == 0)
        #expect(image.alpha(x: 0, y: 1) == 0)
        // Outside the image, the nearest pixel.
        #expect(image.alpha(x: -5, y: -5) == 255)
    }

    @Test func bytesThatArentAPNGImageAreRefused() throws {
        #expect(ShapeImage(png: Data("not an image".utf8)) == nil)
        #expect(ShapeImage(png: Data()) == nil)
        let jpeg = try encode(makeImage(width: 4, height: 4) { _, _ in true }, as: .jpeg)
        #expect(ShapeImage(png: jpeg) == nil)
    }

    @Test func coreAnimationStretchesTheImageAsTheHitTestDoes() throws {
        // A 20 × 20 image, at a scale of 2, so 10 × 10 points, with a transparent hole in each corner, of different
        // sizes, which only lands in the right place if the top and the bottom aren't swapped.
        let png = try makePNG(width: 20, height: 20) { x, y in
            let topLeft = x < 2 && y < 6
            let bottomRight = x >= 16 && y >= 18
            return !(topLeft || bottomRight)
        }
        let image = try #require(ShapeImage(png: png))
        let insets = EdgeInsets(top: 4, left: 1, bottom: 2, right: 3)
        let size = Size(width: 90, height: 60)
        let layer = CALayer()
        layer.frame = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        layer.contents = image.image
        layer.contentsScale = 2
        layer.contentsGravity = .resize
        layer.contentsCenter = WindowShaper.contentsCenter(of: image, scale: 2, insets: insets)
        let alpha = try render(layer, size: size, scale: 2)
        let test = ShapeHitTest.image(image, scale: 2, insets: insets, size: size)
        #expect(disagreements(alpha, test, size: size, scale: 2) <= 4)
        // With the top and the bottom insets swapped, the holes land elsewhere, so the comparison tells them apart.
        let center = layer.contentsCenter
        layer.contentsCenter = CGRect(x: center.minX, y: 1 - center.maxY, width: center.width, height: center.height)
        #expect(try disagreements(render(layer, size: size, scale: 2), test, size: size, scale: 2) > 20)
        // The top-left hole is 1 × 3 points, fixed in the corner.
        #expect(!test.contains(Point(x: 0.5, y: 2.5)))
        #expect(test.contains(Point(x: 0.5, y: 3.5)))
    }

    // MARK: Helpers

    /// The alpha of each pixel of `layer` drawn by Core Animation at `size`, with `scale` pixels in a point, row by row
    /// from the top.
    private func render(_ layer: CALayer, size: Size, scale: Double = 1) throws -> [UInt8] {
        let width = Int(size.width * scale)
        let height = Int(size.height * scale)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.scaleBy(x: scale, y: scale)
            layer.render(in: context)
        }
        return stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
    }

    /// The number of pixels that `alpha` shows clearly inside or outside the shape, but `test` finds on the other side,
    /// at the pixel's centre.
    private func disagreements(_ alpha: [UInt8], _ test: ShapeHitTest, size: Size, scale: Double = 1) -> Int {
        let width = Int(size.width * scale)
        var count = 0
        for (index, value) in alpha.enumerated() where value < 32 || value > 223 {
            let point = Point(
                x: (Double(index % width) + 0.5) / scale,
                y: (Double(index / width) + 0.5) / scale
            )
            if (value > 223) != test.contains(point) {
                count += 1
            }
        }
        return count
    }

    /// An image of `width` × `height` pixels, black where `isOpaque` says and transparent elsewhere, with `(0, 0)` at
    /// the top-left corner.
    private func makeImage(width: Int, height: Int, isOpaque: (Int, Int) -> Bool) throws -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0 ..< height {
            for x in 0 ..< width where isOpaque(x, y) {
                pixels[(y * width + x) * 4 + 3] = 255
            }
        }
        let data = try #require(CFDataCreate(nil, pixels, pixels.count))
        let provider = try #require(CGDataProvider(data: data))
        return try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
    }

    /// The bytes of a PNG image like ``makeImage(width:height:isOpaque:)``'s.
    private func makePNG(width: Int, height: Int, isOpaque: (Int, Int) -> Bool) throws -> Data {
        try encode(makeImage(width: width, height: height, isOpaque: isOpaque), as: .png)
    }

    /// The bytes of `image` in the format of `type`.
    private func encode(_ image: CGImage, as type: UTType) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
