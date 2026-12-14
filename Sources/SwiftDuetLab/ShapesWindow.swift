import Foundation
import SwiftDuet

/// The window in which to try the shapes of a window without a frame, as the user resizes it.
///
/// The page chooses the shape and the corners' radius, and shows the size of the content area, which follows
/// ``didResize(to:)``. The superellipse is a path drawn for each size; the ticket, a PNG image whose corners keep their
/// size while its edges stretch. Shapes are drawn on macOS only, so on Windows and Linux the window stays rectangular.
@Exposed("Web/ShapesWindow.js")
final class ShapesWindow: Window {
    /// The shapes that the page offers.
    enum Kind: String, Codable, Sendable {
        /// The whole window.
        case rectangle
        /// Corners that are quarter circles.
        case circular
        /// Continuous corners, like those of macOS's windows.
        case continuous
        /// A superellipse that fills the window.
        case superellipse
        /// The ticket image, stretched in nine parts.
        case ticket
    }

    /// The shape the window has.
    @Tell var kind: Kind = .continuous
    /// The radius of the corners of a rounded rectangle, in points.
    @Tell var radius: Double = 24
    /// The size of the content area, as the page shows it.
    @Tell var sizeText = ""

    /// The bytes of the ticket image, a PNG at twice the density, with a concave notch in each corner.
    private let ticket = Bundle.module.url(forResource: "ticket", withExtension: "png").flatMap {
        try? Data(contentsOf: $0)
    }

    /// The page with the choice of shape, the radius and the size.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "shapes", withExtension: "html")!)
    }

    /// Creates the window, without a frame, in the bottom-left corner of the screen.
    init() {
        super.init(
            title: "SwiftDuet Lab: Shapes",
            size: Size(width: 420, height: 300),
            position: .bottomLeft,
            configuration: .normal.frameless(true).minimumSize(Size(width: 240, height: 180))
        )
        sizeText = Self.text(of: size)
    }

    /// The shape that the page chose, at the window's size.
    override func shape(for size: Size) -> WindowShape {
        switch kind {
        case .rectangle:
            .rectangle
        case .circular:
            .roundedRectangle(cornerRadius: radius, style: .circular)
        case .continuous:
            .roundedRectangle(cornerRadius: radius, style: .continuous)
        case .superellipse:
            .path(Self.superellipse(in: size))
        case .ticket:
            ticket.map { .image(png: $0, scale: 2, insets: EdgeInsets(all: 24)) } ?? .rectangle
        }
    }

    /// Gives the window another shape.
    @Invocable func setKind(_ kind: Kind) {
        self.kind = kind
        invalidateShape()
    }

    /// Changes the radius of the corners, which can't be negative.
    @Invocable func setRadius(_ radius: Double) {
        self.radius = max(0, radius)
        invalidateShape()
    }

    /// Shows the new size in the page.
    override func didResize(to size: Size) {
        sizeText = Self.text(of: size)
    }

    /// The superellipse `|x / a|⁵ + |y / b|⁵ = 1` that fills `size`, as a polygon of 720 sides.
    private static func superellipse(in size: Size) -> ShapePath {
        let a = size.width / 2
        let b = size.height / 2
        let exponent = 2.0 / 5.0
        return ShapePath { path in
            for step in 0 ..< 720 {
                let angle = Double(step) / 720 * 2 * .pi
                let cosine = cos(angle)
                let sine = sin(angle)
                let point = Point(
                    x: a + a * (cosine < 0 ? -1 : 1) * pow(abs(cosine), exponent),
                    y: b + b * (sine < 0 ? -1 : 1) * pow(abs(sine), exponent)
                )
                if step == 0 {
                    path.move(to: point)
                }
                else {
                    path.addLine(to: point)
                }
            }
            path.closeSubpath()
        }
    }

    /// The text of a size, in whole points.
    private static func text(of size: Size) -> String {
        "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }
}
