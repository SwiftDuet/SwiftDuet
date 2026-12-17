@testable import SwiftDuet
import Foundation
import Testing

@MainActor
struct WindowPositionTests {
    /// A screen whose visible area starts below a menu bar.
    private let screen = Rect(origin: Point(x: 0, y: 25), size: Size(width: 1000, height: 700))
    /// The frame of the window being placed.
    private let size = Size(width: 200, height: 100)

    private func origin(_ position: WindowPosition, reference: Rect? = nil) -> Point {
        position.origin(of: size, in: screen, reference: reference)
    }

    @Test func cornersAndSidesAreInsideTheVisibleArea() {
        #expect(origin(.center) == Point(x: 400, y: 325))
        #expect(origin(.topLeft) == Point(x: 20, y: 45))
        #expect(origin(.top) == Point(x: 400, y: 45))
        #expect(origin(.topRight) == Point(x: 780, y: 45))
        #expect(origin(.left) == Point(x: 20, y: 325))
        #expect(origin(.right) == Point(x: 780, y: 325))
        #expect(origin(.bottomLeft) == Point(x: 20, y: 605))
        #expect(origin(.bottom) == Point(x: 400, y: 605))
        #expect(origin(.bottomRight) == Point(x: 780, y: 605))
        #expect(origin(.topLeft(margin: 40)) == Point(x: 40, y: 65))
        #expect(origin(.bottomRight(margin: 0)) == Point(x: 800, y: 625))
    }

    @Test func windowsLargerThanTheScreenKeepTheirTopLeftCornerVisible() {
        let large = Size(width: 1500, height: 900)
        #expect(WindowPosition.center.origin(of: large, in: screen, reference: nil) == Point(x: 0, y: 25))
        #expect(WindowPosition.bottomRight.origin(of: large, in: screen, reference: nil) == Point(x: 0, y: 25))
    }

    @Test func aPositionBesideAWindowDoesntKeepItAlive() {
        weak var released: Window?
        var position: WindowPosition?
        do {
            let other = Window()
            released = other
            position = .beside(other, .rightTop)
        }
        #expect(released == nil)
        #expect(position != nil)
    }

    @Test func windowsArePlacedBesideOthers() {
        let other = Window()
        let reference = Rect(origin: Point(x: 300, y: 200), size: Size(width: 240, height: 180))
        #expect(origin(.beside(other, .rightTop), reference: reference) == Point(x: 548, y: 200))
        #expect(origin(.beside(other, .leftTop), reference: reference) == Point(x: 92, y: 200))
        #expect(origin(.beside(other, .belowLeft), reference: reference) == Point(x: 300, y: 388))
        #expect(origin(.beside(other, .aboveLeft), reference: reference) == Point(x: 300, y: 92))
        #expect(origin(.beside(other, .rightTop, spacing: 0), reference: reference) == Point(x: 540, y: 200))
    }

    @Test func windowsAreAlignedAlongTheSideTheyArePlacedOn() {
        let other = Window()
        // The window is 200 × 100 and the other 240 × 180, so the middles and centres are 40 and 40 apart.
        let reference = Rect(origin: Point(x: 300, y: 200), size: Size(width: 240, height: 180))
        #expect(origin(.beside(other, .leftTop), reference: reference) == Point(x: 92, y: 200))
        #expect(origin(.beside(other, .leftMiddle), reference: reference) == Point(x: 92, y: 240))
        #expect(origin(.beside(other, .leftBottom), reference: reference) == Point(x: 92, y: 280))
        #expect(origin(.beside(other, .rightTop), reference: reference) == Point(x: 548, y: 200))
        #expect(origin(.beside(other, .rightMiddle), reference: reference) == Point(x: 548, y: 240))
        #expect(origin(.beside(other, .rightBottom), reference: reference) == Point(x: 548, y: 280))
        #expect(origin(.beside(other, .aboveLeft), reference: reference) == Point(x: 300, y: 92))
        #expect(origin(.beside(other, .aboveCenter), reference: reference) == Point(x: 320, y: 92))
        #expect(origin(.beside(other, .aboveRight), reference: reference) == Point(x: 340, y: 92))
        #expect(origin(.beside(other, .belowLeft), reference: reference) == Point(x: 300, y: 388))
        #expect(origin(.beside(other, .belowCenter), reference: reference) == Point(x: 320, y: 388))
        #expect(origin(.beside(other, .belowRight), reference: reference) == Point(x: 340, y: 388))
        #expect(origin(.beside(other, .rightMiddle, spacing: 0), reference: reference) == Point(x: 540, y: 240))
    }

    @Test func windowsBesideOthersStayOnTheScreen() {
        let other = Window()
        let nearTheEdge = Rect(origin: Point(x: 850, y: 30), size: Size(width: 100, height: 100))
        #expect(origin(.beside(other, .rightTop), reference: nearTheEdge) == Point(x: 800, y: 30))
        #expect(origin(.beside(other, .aboveLeft), reference: nearTheEdge) == Point(x: 800, y: 25))
        #expect(origin(.beside(other, .rightTop), reference: nil) == Point(x: 400, y: 325))
    }

    @Test func cascadesStartInTheCentreAndWrapAround() {
        #expect(origin(.cascade) == Point(x: 400, y: 325))
        let last = Rect(origin: Point(x: 100, y: 100), size: Size(width: 300, height: 200))
        #expect(origin(.cascade, reference: last) == Point(x: 124, y: 124))
        let nearTheBottom = Rect(origin: Point(x: 100, y: 610), size: Size(width: 300, height: 100))
        #expect(origin(.cascade, reference: nearTheBottom) == Point(x: 20, y: 45))
    }

    @Test func pointsAreUsedAsTheyAre() {
        #expect(origin(.point(Point(x: -50, y: 2000))) == Point(x: -50, y: 2000))
        #expect(WindowPosition.point(Point(x: 1, y: 2)).point == Point(x: 1, y: 2))
        #expect(WindowPosition.center.point == nil)
    }
}
