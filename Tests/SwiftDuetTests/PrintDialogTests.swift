@testable import SwiftDuet
import AppKit
import Foundation
import PDFKit
import Testing

/// A print dialog that never prints: the test answers it.
@MainActor
final class FakePrintDialog: PlatformPrintDialog {
    let dialog: PrintDialog
    private(set) var window: NativeWindow?
    private(set) var wasCancelled = false
    private var completion: (@MainActor (PrintOutcome) -> Void)?

    init(_ dialog: PrintDialog) {
        self.dialog = dialog
    }

    func run(on window: NativeWindow, completion: @escaping @MainActor (PrintOutcome) -> Void) {
        self.window = window
        self.completion = completion
    }

    func cancel() {
        wasCancelled = true
        end(.cancelled)
    }

    /// Ends the dialog with the given outcome.
    func end(_ outcome: PrintOutcome) {
        let completion = completion
        self.completion = nil
        completion?(outcome)
    }
}

/// The print dialogs that a presenter would have shown.
@MainActor
final class FakePrintDialogs {
    private(set) var shown: [FakePrintDialog] = []

    /// Makes `presenter` create fake print dialogs from now on.
    init(replacingThoseOf presenter: DialogPresenter) {
        presenter.makePrintDialog = { dialog, _ in
            let fake = FakePrintDialog(dialog)
            self.shown.append(fake)
            return fake
        }
    }

    /// Waits for the dialog number `index`, or fails if it isn't shown in time.
    func dialog(_ index: Int = 0) async throws -> FakePrintDialog {
        let deadline = Date.now.addingTimeInterval(20)
        while shown.count <= index, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        return try #require(index < shown.count ? shown[index] : nil, "the dialog was not shown")
    }
}

@MainActor
@Suite(.serialized)
struct PrintDialogTests {
    private static let html = Data("<!doctype html><title>Report</title><p>Hello, paper</p>".utf8)

    /// An attached, hidden window.
    private func attachedWindow(_ page: any Page = LiteralPage(html: Data())) -> Window {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = PrintingWindow(page: page)
        Desktop.shared.attach(window)
        return window
    }

    /// Shows `dialog` over the hidden `window` through its presenter, which `Window.present(_:)` would only do for a
    /// visible window.
    private func present(_ dialog: PrintDialog, over window: Window) async throws -> PrintOutcome {
        let native = try #require(window.native)
        return await window.dialogs.present(dialog, on: native, owner: window)
    }

    // MARK: Modifiers

    @Test func modifiersChangeEveryPlatformThatCanDoIt() {
        let dialog = PrintDialog.print(.pdf(Data()))
            .jobName("Invoice")
            .orientation(.landscape)
            .showsDialog(false)
            .printsBackgrounds(false)
        #expect(dialog.appKit.jobTitle == "Invoice")
        #expect(dialog.appKit.orientation == .landscape)
        #expect(!dialog.appKit.showsPrintPanel)
        #expect(!dialog.appKit.printsBackgrounds)
        #expect(dialog.win32.orientation == .landscape)
        #expect(!dialog.win32.showsDialog)
        #expect(!dialog.win32.printsBackgrounds)
        #expect(dialog.document == .pdf(Data()))
    }

    @Test func theDefaultsShowTheDialogAndPrintBackgrounds() {
        let dialog = PrintDialog.print(.page(LiteralPage(html: Self.html)))
        #expect(dialog.appKit.jobTitle == nil)
        #expect(dialog.appKit.orientation == nil)
        #expect(dialog.appKit.showsPrintPanel)
        #expect(dialog.appKit.showsProgressPanel)
        #expect(dialog.appKit.printsBackgrounds)
        #expect(dialog.appKit.pdfScaling == .downToFit)
        #expect(dialog.appKit.rotatesPDFPages)
        #expect(dialog.win32.showsDialog)
        #expect(dialog.win32.printsBackgrounds)
        #expect(!dialog.win32.printsHeaderAndFooter)
        #expect(dialog.win32.scaleFactor == 1)
    }

    @Test func theOrientationReachesThePrintInfo() {
        let window = attachedWindow()
        defer { window.close() }
        let landscape = NativePrintDialog(.print(.pdf(Data())).orientation(.landscape), owner: window)
        #expect(landscape.printInfo.orientation == .landscape)
        let portrait = NativePrintDialog(.print(.pdf(Data())).orientation(.portrait), owner: window)
        #expect(portrait.printInfo.orientation == .portrait)
    }

    // MARK: Rules

    @Test func printingFromADetachedWindowIsAProgrammingError() async {
        let window = PrintingWindow(page: LiteralPage(html: Data()))
        let dialogs = FakePrintDialogs(replacingThoseOf: window.dialogs)
        let recorder = ProgrammingErrorRecorder()
        let outcome = await ProgrammingErrors.$recorder.withValue(recorder) {
            await window.present(.print(.pdf(Data())))
        }
        #expect(outcome == .cancelled)
        #expect(recorder.messages.count == 1)
        #expect(dialogs.shown.isEmpty)
    }

    @Test func printingFromAHiddenWindowIsAProgrammingError() async {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakePrintDialogs(replacingThoseOf: window.dialogs)
        let recorder = ProgrammingErrorRecorder()
        let outcome = await ProgrammingErrors.$recorder.withValue(recorder) {
            await window.present(.print(.pdf(Data())))
        }
        #expect(outcome == .cancelled)
        #expect(recorder.messages.count == 1)
        #expect(dialogs.shown.isEmpty)
    }

    @Test func theOutcomeIsTheDialogs() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakePrintDialogs(replacingThoseOf: window.dialogs)

        for (index, outcome) in [PrintOutcome.printed, .cancelled, .failed].enumerated() {
            async let answer = present(.print(.pdf(Data())), over: window)
            let dialog = try await dialogs.dialog(index)
            #expect(dialog.window === window.native)
            dialog.end(outcome)
            #expect(try await answer == outcome)
        }
    }

    @Test func aWindowShowsOneDialogAtATimeOfEitherKind() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let prints = FakePrintDialogs(replacingThoseOf: window.dialogs)
        let files = FakeFileDialogs(replacingThoseOf: window.dialogs)

        async let printed = present(.print(.pdf(Data())), over: window)
        let dialog = try await prints.dialog()
        #expect(try await present(.print(.pdf(Data())), over: window) == .cancelled)
        #expect(await window.present(.openFile) == nil)
        #expect(prints.shown.count == 1)
        #expect(files.shown.isEmpty)
        dialog.end(.printed)
        #expect(try await printed == .printed)

        async let file = window.present(.openFile)
        let fileDialog = try await files.dialog()
        #expect(try await present(.print(.pdf(Data())), over: window) == .cancelled)
        #expect(prints.shown.count == 1)
        fileDialog.choose([])
        #expect(await file == nil)
    }

    @Test func closingTheWindowDismissesTheDialog() async throws {
        let window = attachedWindow()
        let dialogs = FakePrintDialogs(replacingThoseOf: window.dialogs)

        async let outcome = present(.print(.pdf(Data())), over: window)
        let dialog = try await dialogs.dialog()
        window.close()
        #expect(dialog.wasCancelled)
        #expect(try await outcome == .cancelled)
    }

    @Test func cancellingTheTaskDismissesTheDialog() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakePrintDialogs(replacingThoseOf: window.dialogs)
        let native = try #require(window.native)

        let task = Task { await window.dialogs.present(.print(.pdf(Data())), on: native, owner: window) }
        let dialog = try await dialogs.dialog()
        task.cancel()
        #expect(await task.value == .cancelled)
        #expect(dialog.wasCancelled)
    }

    // MARK: Printing to a file

    /// Prints `document` to a PDF file with the macOS dialog, without panels, and reads the file.
    private func printed(_ document: PrintDocument, from window: Window) async throws -> (PrintOutcome, PDFDocument?) {
        let native = try #require(window.native)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftDuet-\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let dialog = NativePrintDialog(.print(document), owner: window)
        dialog.savingURL = url
        let outcome = await withCheckedContinuation { continuation in
            dialog.run(on: native) { continuation.resume(returning: $0) }
        }
        return (outcome, PDFDocument(url: url))
    }

    @Test func aLiteralPageIsPrinted() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let (outcome, pdf) = try await printed(.page(LiteralPage(html: Self.html)), from: window)
        #expect(outcome == .printed)
        let document = try #require(pdf)
        #expect(document.pageCount == 1)
        #expect(document.string?.contains("Hello, paper") == true)
    }

    @Test func aLocalPageIsPrintedWithWhatIsBesideIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftDuet-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("""
        <!doctype html><link rel="stylesheet" href="print.css">
        <p class="first">First page</p><p class="second">Second page</p>
        """.utf8).write(to: directory.appendingPathComponent("index.html"))
        try Data("""
        .second { break-before: page; }
        .second::after { content: " with style"; }
        """.utf8).write(to: directory.appendingPathComponent("print.css"))

        let window = attachedWindow()
        defer { window.close() }
        let (outcome, pdf) = try await printed(
            .page(LocalPage(index: directory.appendingPathComponent("index.html"))),
            from: window
        )
        #expect(outcome == .printed)
        let document = try #require(pdf)
        #expect(document.pageCount == 2)
        #expect(document.page(at: 1)?.string?.contains("with style") == true)
    }

    @Test func aPDFDocumentIsPrinted() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let (_, source) = try await printed(.page(LiteralPage(html: Self.html)), from: window)
        let data = try #require(source?.dataRepresentation())

        let (outcome, pdf) = try await printed(.pdf(data), from: window)
        #expect(outcome == .printed)
        #expect(pdf?.pageCount == 1)
        #expect(pdf?.string?.contains("Hello, paper") == true)
    }

    @Test func whatCantBeReadFails() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let (unreadable, _) = try await printed(.pdf(Data("not a PDF".utf8)), from: window)
        #expect(unreadable == .failed)
        let missing = URL(fileURLWithPath: "/nonexistent/SwiftDuet.pdf")
        let (absent, _) = try await printed(.pdfFile(missing), from: window)
        #expect(absent == .failed)
    }

    @Test func aPDFDocumentThatIsNotAFileIsAProgrammingError() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let url = try #require(URL(string: "https://example.com/invoice.pdf"))
        let recorder = ProgrammingErrorRecorder()
        let outcome = try await ProgrammingErrors.$recorder.withValue(recorder) {
            try await printed(.pdfFile(url), from: window).0
        }
        #expect(outcome == .failed)
        #expect(recorder.messages.count == 1)
    }
}

/// A window that stays hidden when its page loads.
private final class PrintingWindow: Window {
    private let shownPage: any Page

    override var page: any Page {
        shownPage
    }

    init(page: any Page) {
        shownPage = page
        super.init(size: Size(width: 200, height: 100))
    }

    override func didLoad() {
    }
}
