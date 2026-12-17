import Foundation
import SwiftDuet

/// Demonstration window for custom frameless window shapes during interactive resizing.
///
/// The page selects the shape and corner radius and displays the content area dimensions from ``didResize(to:)``. The
/// superellipse is generated as a path for each window size; the ticket is a nine-part stretched PNG whose corner
/// notches keep a fixed size while its edges stretch. Custom shapes are supported only on macOS; Windows and Linux
/// windows remain rectangular.
@Exposed("Web/ShapesWindow.js")
final class ShapesWindow: Window {
    /// Window shape options exposed on the page.
    enum Kind: String, Codable, Sendable {
        /// Standard rectangular bounds.
        case rectangle
        /// Rounded rectangle with circular quarter-circle corners.
        case circular
        /// Rounded rectangle with continuous curvature corners, matching macOS windows.
        case continuous
        /// A superellipse fitting the window dimensions.
        case superellipse
        /// A ticket mask image using nine-part stretching.
        case ticket
    }

    /// Currently active window shape.
    @Tell var kind: Kind = .continuous
    /// Corner radius in points used for rounded-rectangle shapes.
    @Tell var radius: Double = 24
    /// Formatted content area dimensions shown on the page.
    @Tell var sizeText = ""

    /// 2x PNG ticket mask with concave corner notches.
    private let ticket = Bundle.module.url(forResource: "ticket", withExtension: "png").flatMap {
        try? Data(contentsOf: $0)
    }

    /// HTML page hosting shape controls and live dimensions.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "shapes", withExtension: "html")!)
    }

    /// Creates the frameless window positioned in the bottom-left corner of the screen.
    init() {
        super.init(
            title: "SwiftDuet Lab: Shapes",
            size: Size(width: 420, height: 300),
            position: .bottomLeft,
            configuration: .normal.frameless(true).minimumSize(Size(width: 240, height: 180))
        )
        sizeText = Self.text(of: size)
    }

    /// Builds the selected ``WindowShape`` for the given `size`.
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

    /// Switches to `kind` and triggers a shape update.
    @Invocable func setKind(_ kind: Kind) {
        self.kind = kind
        invalidateShape()
    }

    /// Updates the corner radius (clamped to non-negative values) and triggers a shape update.
    @Invocable func setRadius(_ radius: Double) {
        self.radius = max(0, radius)
        invalidateShape()
    }

    /// Updates the displayed content size after a resize.
    override func didResize(to size: Size) {
        sizeText = Self.text(of: size)
    }

    /// Samples the superellipse `|x / a|⁵ + |y / b|⁵ = 1` fitted to `size` as a 720-vertex polygon.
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

    /// Formats `size` as rounded integer points (for example, `"420 × 300"`).
    private static func text(of size: Size) -> String {
        "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }
}
