@testable import SwiftDuet
import Foundation
import Testing

/// A window whose shape is whatever the test sets, and which can invalidate its shape while it's being asked for it.
@MainActor
private final class ShapingWindow: Window {
    var nextShape = WindowShape.rectangle
    var invalidatesWhileShaping = false
    private(set) var askedSizes: [Size] = []

    override func shape(for size: Size) -> WindowShape {
        askedSizes.append(size)
        if invalidatesWhileShaping {
            invalidateShape()
        }
        return nextShape
    }
}

@MainActor
struct WindowShapeTests {
    private func recording(_ body: () -> Void) -> [String] {
        let recorder = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(recorder, operation: body)
        return recorder.messages
    }

    // MARK: ShapePath

    @Test func aLineBeforeAnyMoveStartsAtTheTopLeftCorner() {
        let path = ShapePath { $0.addLine(to: Point(x: 10, y: 0)) }
        #expect(path.elements == [.move(Point(x: 0, y: 0)), .line(Point(x: 10, y: 0))])
    }

    @Test func closingAnEmptyPathDoesNothing() {
        var path = ShapePath()
        path.closeSubpath()
        #expect(path.isEmpty)
    }

    @Test func rectanglesAreClosedSubpathsDrawnClockwise() {
        let path = ShapePath { $0.addRect(Rect(x: 1, y: 2, width: 10, height: 20)) }
        #expect(path.elements == [
            .move(Point(x: 1, y: 2)),
            .line(Point(x: 11, y: 2)),
            .line(Point(x: 11, y: 22)),
            .line(Point(x: 1, y: 22)),
            .close,
        ])
    }

    @Test func ellipsesAreFourCurvesThatPassThroughTheMiddlesOfTheSides() {
        let path = ShapePath { $0.addEllipse(in: Rect(x: 0, y: 0, width: 40, height: 20)) }
        #expect(path.elements.count == 6)
        let ends = path.elements.compactMap { element -> Point? in
            switch element {
            case let .move(point), let .curve(point, _, _): point
            default: nil
            }
        }
        #expect(ends == [
            Point(x: 40, y: 10),
            Point(x: 20, y: 20),
            Point(x: 0, y: 10),
            Point(x: 20, y: 0),
            Point(x: 40, y: 10),
        ])
    }

    // MARK: Shapes that can't be drawn

    @Test func shapesThatCanBeDrawnHaveNoProblem() {
        let shapes: [WindowShape] = [
            .rectangle,
            .roundedRectangle(cornerRadius: 0),
            .roundedRectangle(cornerRadius: 12, style: .circular),
            .path(ShapePath()),
            .image(png: Data(), scale: 2, insets: EdgeInsets(all: 4)),
        ]
        for shape in shapes {
            #expect(shape.problem == nil)
        }
    }

    @Test func shapesThatCantBeDrawnSaySo() {
        let shapes: [WindowShape] = [
            .roundedRectangle(cornerRadius: -1),
            .roundedRectangle(cornerRadius: .nan),
            .path(ShapePath { $0.move(to: Point(x: .infinity, y: 0)) }),
            .image(png: Data(), scale: 0),
            .image(png: Data(), scale: .nan),
            .image(png: Data(), insets: EdgeInsets(top: -1, left: 0, bottom: 0, right: 0)),
        ]
        for shape in shapes {
            #expect(shape.problem != nil)
        }
    }

    @Test func theDefaultShapeIsARectangle() {
        let window = Window()
        #expect(window.readShape(for: Size(width: 100, height: 100)) == .rectangle)
    }

    @Test func aShapeThatCantBeDrawnIsAProgrammingErrorReportedOnceAndBecomesARectangle() {
        let window = ShapingWindow()
        window.nextShape = .roundedRectangle(cornerRadius: -4)
        var shapes: [WindowShape] = []
        let messages = recording {
            shapes.append(window.readShape(for: Size(width: 100, height: 100)))
            shapes.append(window.readShape(for: Size(width: 120, height: 100)))
        }
        #expect(shapes == [.rectangle, .rectangle])
        #expect(messages.count == 1)
        #expect(messages.first?.contains("ShapingWindow.shape(for:)") == true)

        // Once the window returns a good shape, a bad one is reported again.
        window.nextShape = .roundedRectangle(cornerRadius: 4)
        #expect(window.readShape(for: Size(width: 100, height: 100)) == .roundedRectangle(cornerRadius: 4))
        window.nextShape = .roundedRectangle(cornerRadius: -4)
        #expect(recording { _ = window.readShape(for: Size(width: 100, height: 100)) }.count == 1)
    }

    @Test func aShapeWithANaNIsReportedOnce() {
        let window = ShapingWindow()
        window.nextShape = .roundedRectangle(cornerRadius: .nan)
        let messages = recording {
            _ = window.readShape(for: Size(width: 100, height: 100))
            _ = window.readShape(for: Size(width: 120, height: 100))
            _ = window.readShape(for: Size(width: 140, height: 100))
        }
        #expect(messages.count == 1)
    }

    @Test func invalidatingTheShapeWhileItsBeingReadIsAProgrammingError() {
        let window = ShapingWindow()
        window.invalidatesWhileShaping = true
        let messages = recording {
            _ = window.readShape(for: Size(width: 100, height: 100))
        }
        #expect(messages.count == 1)
        #expect(messages.first?.contains("invalidateShape()") == true)
    }

    @Test func invalidatingTheShapeOfADetachedWindowDoesNothing() {
        let window = ShapingWindow()
        let messages = recording { window.invalidateShape() }
        #expect(messages.isEmpty)
        #expect(window.askedSizes.isEmpty)
    }
}
