@testable import SwiftDuet
import AppKit
import Foundation
import Testing

/// A share sheet that never appears: the test answers it.
@MainActor
private final class FakeShareSheet: PlatformShareSheet {
    private(set) var window: NativeWindow?
    private(set) var wasCancelled = false
    private var completion: (@MainActor (ShareOutcome) -> Void)?

    func run(on window: NativeWindow, completion: @escaping @MainActor (ShareOutcome) -> Void) {
        self.window = window
        self.completion = completion
    }

    func cancel() {
        wasCancelled = true
        end(.cancelled)
    }

    /// Ends the sheet with the given outcome.
    func end(_ outcome: ShareOutcome) {
        let completion = completion
        self.completion = nil
        completion?(outcome)
    }
}

/// The share sheets that a presenter would have shown.
@MainActor
private final class FakeShareSheets {
    private(set) var shown: [FakeShareSheet] = []

    /// Makes `presenter` create fake share sheets from now on.
    init(replacingThoseOf presenter: DialogPresenter) {
        presenter.makeShareSheet = { _, _ in
            let fake = FakeShareSheet()
            self.shown.append(fake)
            return fake
        }
    }

    /// Waits for the sheet number `index`, or fails if it isn't shown in time.
    func sheet(_ index: Int = 0) async throws -> FakeShareSheet {
        let deadline = Date.now.addingTimeInterval(20)
        while shown.count <= index, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        return try #require(index < shown.count ? shown[index] : nil, "the share sheet was not shown")
    }
}

/// A window that stays hidden when its page loads.
private final class SharingWindow: Window {
    override var page: any Page {
        LiteralPage(html: Data())
    }

    override func didLoad() {
    }
}

@MainActor
@Suite(.serialized)
struct ShareSheetPresentationTests {
    private static let sheet = ShareSheet.share(.text("Hello"))

    /// An attached, hidden window.
    private func attachedWindow() -> Window {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = SharingWindow(size: Size(width: 200, height: 100))
        Desktop.shared.attach(window)
        return window
    }

    /// Shows the sheet over the hidden `window` through its presenter, which `Window.present(_:)` would only do for a
    /// visible window.
    private func share(from window: Window) async throws -> ShareOutcome {
        let native = try #require(window.native)
        return await window.dialogs.present(Self.sheet, on: native, owner: window)
    }

    // MARK: Rules

    @Test func sharingFromAWindowThatIsNotShownIsAProgrammingError() async {
        let detached = SharingWindow(size: Size(width: 200, height: 100))
        let hidden = attachedWindow()
        defer { hidden.close() }
        for window in [detached, hidden] {
            let sheets = FakeShareSheets(replacingThoseOf: window.dialogs)
            let recorder = ProgrammingErrorRecorder()
            let outcome = await ProgrammingErrors.$recorder.withValue(recorder) {
                await window.present(Self.sheet)
            }
            #expect(outcome == .cancelled)
            #expect(recorder.messages.count == 1)
            #expect(sheets.shown.isEmpty)
        }
    }

    @Test func theOutcomeIsTheSheets() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let sheets = FakeShareSheets(replacingThoseOf: window.dialogs)
        for (index, outcome) in [ShareOutcome.shared, .cancelled, .failed].enumerated() {
            async let answer = share(from: window)
            let sheet = try await sheets.sheet(index)
            #expect(sheet.window === window.native)
            sheet.end(outcome)
            #expect(try await answer == outcome)
        }
    }

    @Test func aWindowShowsOneSheetAtATime() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let sheets = FakeShareSheets(replacingThoseOf: window.dialogs)
        async let first = share(from: window)
        let sheet = try await sheets.sheet()
        #expect(try await share(from: window) == .cancelled)
        #expect(await window.present(.openFile) == nil)
        #expect(sheets.shown.count == 1)
        sheet.end(.shared)
        #expect(try await first == .shared)
    }

    @Test func closingTheWindowDismissesTheSheet() async throws {
        let window = attachedWindow()
        let sheets = FakeShareSheets(replacingThoseOf: window.dialogs)
        async let outcome = share(from: window)
        let sheet = try await sheets.sheet()
        window.close()
        #expect(sheet.wasCancelled)
        #expect(try await outcome == .cancelled)
    }

    @Test func cancellingTheTaskDismissesTheSheet() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let sheets = FakeShareSheets(replacingThoseOf: window.dialogs)
        let task = Task { try await share(from: window) }
        let sheet = try await sheets.sheet()
        task.cancel()
        #expect(try await task.value == .cancelled)
        #expect(sheet.wasCancelled)
    }

    // MARK: The picker

    @Test func thePickerTakesTheItemsInOrder() throws {
        let link = try #require(URL(string: "https://example.com"))
        let file = URL(fileURLWithPath: "/tmp/Report.pdf")
        let window = SharingWindow(size: Size(width: 200, height: 100))
        let sheet = NativeShareSheet(.share(.text("Hello"), .link(link), .file(file)), owner: window)
        #expect(sheet.pickerItems.count == 3)
        #expect(sheet.pickerItems[0] as? String == "Hello")
        #expect(sheet.pickerItems[1] as? URL == link)
        #expect(sheet.pickerItems[2] as? URL == file)
    }

    @Test func thePickerOpensFromTheVisiblePartOfTheAnchor() {
        let page = CGRect(x: 0, y: 0, width: 200, height: 100)
        let pointer = CGPoint(x: 50, y: 60)
        let atPointer = CGRect(x: 50, y: 60, width: 1, height: 1)
        /// The area for `anchor` with the pointer at `position`.
        func area(_ anchor: Rect?, _ position: CGPoint) -> CGRect {
            NativeShareSheet.area(for: anchor, pointer: position, in: page)
        }
        #expect(area(Rect(x: 10, y: 20, width: 30, height: 40), pointer) == CGRect(x: 10, y: 20, width: 30, height: 40))
        #expect(area(Rect(x: 180, y: 20, width: 40, height: 10), pointer) == CGRect(
            x: 180,
            y: 20,
            width: 20,
            height: 10
        ))
        #expect(area(Rect(x: 10, y: 20, width: 0, height: 0), pointer) == CGRect(x: 10, y: 20, width: 1, height: 1))
        #expect(area(Rect(x: 10, y: 300, width: 30, height: 40), pointer) == atPointer)
        #expect(area(nil, pointer) == atPointer)
        #expect(area(nil, CGPoint(x: -5, y: 60)) == CGRect(x: 100, y: 50, width: 1, height: 1))
    }
}
