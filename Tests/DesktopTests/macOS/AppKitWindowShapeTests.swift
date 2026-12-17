@testable import SwiftDuet
import AppKit
import Foundation
import QuartzCore
import Testing

/// A hidden window whose shape is whatever the test sets.
@MainActor
private final class ShapedWindow: Window {
    var nextShape = WindowShape.rectangle
    private(set) var askedSizes: [Size] = []
    private(set) var mouseEvents: [String] = []

    override var page: any Page {
        LiteralPage(html: "<!doctype html><body style='background: white'></body>")
    }

    init(configuration: WindowConfiguration = .normal.frameless(true)) {
        super.init(size: Size(width: 200, height: 100), configuration: configuration)
    }

    override func didLoad() {
    }

    override func shape(for size: Size) -> WindowShape {
        askedSizes.append(size)
        return nextShape
    }

    override func mouseDidEnter() {
        mouseEvents.append("enter")
    }

    override func mouseDidLeave() {
        mouseEvents.append("leave")
    }
}

/// Windows cut to their shapes by AppKit.
@MainActor
@Suite(.serialized)
struct AppKitWindowShapeTests {
    init() {
        Desktop.shared.terminatesAfterLastWindowClosed = false
    }

    private func recording(_ body: () -> Void) -> [String] {
        let recorder = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(recorder, operation: body)
        return recorder.messages
    }

    /// The content view's layer, whose mask is the shape.
    private func shapedLayer(of window: Window) throws -> CALayer {
        let view = try #require(window.native?.window.contentView as? ShapedContentView)
        return try #require(view.layer)
    }

    @Test func onlyWindowsWithoutAFrameHoldTheirPageInAViewThatCanBeShaped() throws {
        let frameless = ShapedWindow()
        let framed = ShapedWindow(configuration: .normal)
        Desktop.shared.attach(frameless)
        Desktop.shared.attach(framed)
        defer {
            frameless.close()
            framed.close()
        }
        #expect(frameless.native?.window.contentView is ShapedContentView)
        #expect(!(framed.native?.window.contentView is ShapedContentView))
        // The mask is drawn in the view's coordinates, whose y grows upwards.
        #expect(try shapedLayer(of: frameless).contentsAreFlipped() == false)
    }

    @Test func theShapeIsAskedForWhenTheWindowIsAttachedAndAtEachNewSize() throws {
        let window = ShapedWindow()
        window.nextShape = .roundedRectangle(cornerRadius: 12)
        Desktop.shared.attach(window)
        defer { window.close() }
        #expect(window.askedSizes == [Size(width: 200, height: 100)])

        window.size = Size(width: 300, height: 150)
        #expect(window.askedSizes.last == Size(width: 300, height: 150))
        let mask = try #require(try shapedLayer(of: window).mask)
        #expect(mask.frame == CGRect(x: 0, y: 0, width: 300, height: 150))
    }

    @Test func roundedRectanglesMaskTheWindowWithTheirCorners() throws {
        let window = ShapedWindow()
        window.nextShape = .roundedRectangle(cornerRadius: 16, style: .continuous)
        Desktop.shared.attach(window)
        defer { window.close() }
        let native = try #require(window.native?.window)
        let mask = try #require(try shapedLayer(of: window).mask)
        #expect(type(of: mask) == CALayer.self)
        #expect(mask.cornerRadius == 16)
        #expect(mask.cornerCurve == .continuous)
        #expect(!native.isOpaque)
        #expect(native.backgroundColor == .clear)

        window.nextShape = .roundedRectangle(cornerRadius: 400, style: .circular)
        window.invalidateShape()
        #expect(mask.cornerRadius == 50)
        #expect(mask.cornerCurve == .circular)
        #expect(try shapedLayer(of: window).mask === mask)
    }

    @Test func goingBackToARectangleRemovesTheMaskAndGivesTheWindowBackItsOpacity() throws {
        let window = ShapedWindow()
        window.nextShape = .roundedRectangle(cornerRadius: 16)
        Desktop.shared.attach(window)
        defer { window.close() }
        let native = try #require(window.native?.window)

        window.nextShape = .rectangle
        window.invalidateShape()
        #expect(try shapedLayer(of: window).mask == nil)
        #expect(native.isOpaque)
        #expect(native.backgroundColor != .clear)
        #expect(!native.ignoresMouseEvents)
    }

    @Test func aShapedWindowIsARectangleBeforeItGoesIntoFullScreen() throws {
        let window = ShapedWindow()
        window.nextShape = .roundedRectangle(cornerRadius: 16)
        Desktop.shared.attach(window)
        defer { window.close() }
        let native = try #require(window.native)
        let notification = Notification(name: NSWindow.willEnterFullScreenNotification, object: native.window)

        native.windowWillEnterFullScreen(notification)
        #expect(try shapedLayer(of: window).mask == nil)
        // A transition that fails gives the window its shape back.
        native.windowDidFailToEnterFullScreen(native.window)
        #expect(try shapedLayer(of: window).mask?.cornerRadius == 16)
    }

    @Test func pathsMaskTheWindowWithAShapeLayer() throws {
        let window = ShapedWindow()
        window.nextShape = .path(ShapePath { $0.addEllipse(in: Rect(x: 0, y: 0, width: 200, height: 100)) })
        Desktop.shared.attach(window)
        defer { window.close() }
        let mask = try #require(try shapedLayer(of: window).mask as? CAShapeLayer)
        let path = try #require(mask.path)
        // The path is flipped into the layer's coordinates, whose y grows upwards: the ellipse stays where it is.
        #expect(path.boundingBox == CGRect(x: 0, y: 0, width: 200, height: 100))
        #expect(mask.fillRule == .nonZero)
    }

    @Test func imagesMaskTheWindowWithTheirContents() throws {
        let window = ShapedWindow()
        window.nextShape = try .image(png: onePixelPNG(), scale: 1)
        Desktop.shared.attach(window)
        defer { window.close() }
        let mask = try #require(try shapedLayer(of: window).mask)
        #expect(mask.contents != nil)
        #expect(mask.contentsCenter == CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    @Test func bytesThatArentAPNGImageLeaveTheWindowRectangular() throws {
        let window = ShapedWindow()
        window.nextShape = .image(png: Data("no image".utf8))
        let messages = recording {
            Desktop.shared.attach(window)
        }
        defer { window.close() }
        // Bad bytes are data, reported in the log, not a programming error.
        #expect(messages.isEmpty)
        #expect(try shapedLayer(of: window).mask == nil)
        #expect(window.native?.window.isOpaque == true)
    }

    @Test func aShapeForAWindowWithAFrameIsAProgrammingErrorReportedOnce() throws {
        let window = ShapedWindow(configuration: .normal)
        window.nextShape = .roundedRectangle(cornerRadius: 12)
        let messages = recording {
            Desktop.shared.attach(window)
            window.invalidateShape()
            window.size = Size(width: 260, height: 120)
        }
        defer { window.close() }
        #expect(messages.count == 1)
        #expect(messages.first?.contains("has a title bar") == true)
        // Only when it's attached and invalidated: a window with a frame isn't asked at each size.
        #expect(window.askedSizes.count == 2)
        #expect(window.native?.window.isOpaque == true)
    }

    @Test func theMouseCountsAsInsideOnlyOverTheShape() throws {
        let window = ShapedWindow()
        window.nextShape = .roundedRectangle(cornerRadius: 40, style: .circular)
        Desktop.shared.attach(window)
        defer { window.close() }
        let native = try #require(window.native)
        // In the window's coordinates, whose y grows upwards: the top-left corner, which the shape leaves out, and the
        // middle.
        let corner = NSPoint(x: 2, y: 98)
        let middle = NSPoint(x: 100, y: 50)
        let send = { (name: String, location: NSPoint) throws in
            let event = try #require(NSEvent.mouseEvent(
                with: .mouseMoved,
                location: location,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: native.window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 0,
                pressure: 0
            ))
            _ = native.perform(NSSelectorFromString(name), with: event)
        }

        try send("mouseEntered:", corner)
        #expect(window.mouseEvents.isEmpty)
        try send("mouseMoved:", middle)
        #expect(window.mouseEvents == ["enter"])
        try send("mouseMoved:", corner)
        #expect(window.mouseEvents == ["enter", "leave"])
    }

    @Test func resizableWindowsKeepTheMouseInAMarginAlongTheirRectangle() throws {
        let window = ShapedWindow()
        window.nextShape = .roundedRectangle(cornerRadius: 40, style: .circular)
        Desktop.shared.attach(window)
        defer { window.close() }
        let shaper = try #require(window.native?.shaper)
        // In the top-left corner, which the shape leaves out: the corner's margin, the edge's, and neither.
        #expect(shaper.takesMouse(at: Point(x: 2, y: 2)))
        #expect(shaper.takesMouse(at: Point(x: 7, y: 7)))
        #expect(shaper.takesMouse(at: Point(x: 2, y: 15)))
        #expect(!shaper.takesMouse(at: Point(x: 10, y: 10)))
        #expect(!shaper.takesMouse(at: Point(x: 6, y: 15)))
        // The bottom-right corner, measured from the bottom-right edges.
        #expect(shaper.takesMouse(at: Point(x: 197, y: 97)))
        #expect(!shaper.takesMouse(at: Point(x: 190, y: 90)))
        #expect(shaper.takesMouse(at: Point(x: 100, y: 50)))
    }

    @Test func windowsThatCantBeResizedLetEveryClickOutsideTheShapeThrough() throws {
        let window = ShapedWindow(configuration: .normal.frameless(true).resizable(false))
        window.nextShape = .roundedRectangle(cornerRadius: 40, style: .circular)
        Desktop.shared.attach(window)
        defer { window.close() }
        let shaper = try #require(window.native?.shaper)
        #expect(!shaper.takesMouse(at: Point(x: 2, y: 2)))
        #expect(shaper.takesMouse(at: Point(x: 100, y: 50)))
    }

    @Test func thePageReceivesNoClicksOutsideTheShape() throws {
        let window = ShapedWindow()
        window.nextShape = .roundedRectangle(cornerRadius: 40, style: .circular)
        Desktop.shared.attach(window)
        defer { window.close() }
        let view = try #require(window.native?.window.contentView as? ShapedContentView)
        let frameView = try #require(view.superview)
        // In the view's coordinates, whose y grows upwards: the top-left corner and the middle.
        #expect(view.hitTest(view.convert(NSPoint(x: 2, y: 98), to: frameView)) == nil)
        #expect(view.hitTest(view.convert(NSPoint(x: 100, y: 50), to: frameView)) != nil)

        // Without a shape, the whole view takes clicks.
        window.nextShape = .rectangle
        window.invalidateShape()
        #expect(view.hitTest(view.convert(NSPoint(x: 2, y: 98), to: frameView)) != nil)
    }

    /// The bytes of a PNG image of one opaque pixel.
    private func onePixelPNG() throws -> Data {
        let image = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 1,
            pixelsHigh: 1,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 4,
            bitsPerPixel: 32
        ))
        image.setColor(.black, atX: 0, y: 0)
        return try #require(image.representation(using: .png, properties: [:]))
    }
}
