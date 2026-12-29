@testable import SwiftDuet
import AppKit
import AVFoundation
import Cassette
import CassetteWriting
import Foundation
import SwiftDuetGenerator
import Testing
import WebKit

/// An argument of a method of ``ProbeWindow``.
enum Direction: String, Codable {
    case up
    case down
}

/// An error of a method of ``ProbeWindow``.
struct FileNotFound: LocalizedError {
    var errorDescription: String? {
        "the file was not found"
    }
}

@Exposed("ProbeWindow.js")
final class ProbeWindow: Window {
    /// The page that ``page`` returns.
    var shownPage: any Page

    override var page: any Page {
        shownPage
    }

    init(page: any Page, size: Size? = nil, configuration: WindowConfiguration = .normal) {
        shownPage = page
        super.init(size: size, configuration: configuration)
    }

    convenience init(url: URL) {
        self.init(page: LocalPage(index: url))
    }

    convenience init(html: String, configuration: WindowConfiguration = .normal) {
        self.init(page: LiteralPage(html: html), configuration: configuration)
    }

    @Tell var count = 0
    private(set) var report: String?
    private(set) var loads = 0

    @Invocable func click(direction: Direction) {
        count += direction == .up ? 1 : -1
    }

    @Invocable func open(path: String) throws {
        throw FileNotFound()
    }

    @Invocable func report(text: String) {
        report = text
    }

    @Ask func sum(a: Int, b: Int) async throws(AskError) -> Int
    @Ask func later() async throws(AskError) -> String
    @Ask func nothing() async throws(AskError) -> String?
    @Ask func twice() async throws(AskError) -> String
    @Ask func removed() async throws(AskError) -> Bool
    @Ask func broken() async throws(AskError) -> Bool
    @Ask func closure() async throws(AskError) -> Bool
    @Ask func circular() async throws(AskError) -> Bool
    @Ask func bare() async throws(AskError) -> Bool
    @Ask func nameless() async throws(AskError) -> Bool

    private(set) var sizeWhenLoaded: Size?

    override func didLoad() {
        loads += 1
        sizeWhenLoaded = size
    }
}

/// A window that accepts file drops, whose page has two drop zones, and that records the files dropped on them.
@Exposed
final class DropProbeWindow: Window {
    /// The page's index file.
    let index: URL
    private(set) var drops: [(urls: [URL], zone: String)] = []
    private(set) var loads = 0

    override var page: any Page {
        LocalPage(index: index)
    }

    init(index: URL) {
        self.index = index
        super.init(size: Size(width: 400, height: 300), configuration: .normal.acceptsFileDrops(true))
    }

    @Ask func activeZone() async throws(AskError) -> String?

    override func didLoad() {
        loads += 1
    }

    override func didDropFiles(_ urls: [URL], on zone: String) {
        drops.append((urls, zone))
    }
}

/// Runs a real page in a WKWebView (not shown) and checks what it reports back.
@MainActor
@Suite(.serialized)
struct WebViewTests {
    struct Report: Decodable, Equatable {
        var before: Int
        var after: Int
        var errorType: String
        var stateIsReadOnly: Bool
        var inlineScriptRan: Bool
        var bridgeInIframe: Bool
    }

    private static let page = """
    <!doctype html>
    <html>
    <body>
      <script>window.inlineScriptRan = true</script>
      <iframe srcdoc="<p>frame</p>"></iframe>
      <script src="assets/app.js"></script>
    </body>
    </html>
    """

    private static let script = """
    (async () => {
      await be.ready;
      const before = be.state.count;
      await be.invoke("click", { direction: "up" });
      const after = be.state.count;
      let errorType = "none";
      try { await be.invoke("open", { path: "/x" }); } catch (error) {
        errorType = error instanceof be.BeError ? error.type : String(error);
      }
      let stateIsReadOnly = false;
      try { be.state.count = 9; } catch (error) { stateIsReadOnly = error instanceof TypeError; }
      const frame = document.querySelector("iframe").contentWindow;
      const report = {
        before, after, errorType, stateIsReadOnly,
        inlineScriptRan: window.inlineScriptRan === true,
        bridgeInIframe: frame.be !== undefined,
      };
      await be.invoke("report", { text: JSON.stringify(report) });
    })();
    """

    @Test(.timeLimit(.minutes(1)))
    func pageTalksToTheBackend() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SwiftDuetPage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory.appending(path: "assets"),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(Self.page.utf8).write(to: directory.appending(path: "index.html"))
        try Data(Self.script.utf8).write(to: directory.appending(path: "assets/app.js"))

        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(url: directory.appending(path: "index.html"))
        window.count = 41
        Desktop.shared.attach(window)
        defer { window.close() }

        let deadline = Date.now.addingTimeInterval(20)
        while window.report == nil, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let text = try #require(window.report, "the page did not report back")
        let report = try JSONDecoder().decode(Report.self, from: Data(text.utf8))
        #expect(report == Report(
            before: 41,
            after: 42,
            errorType: "FileNotFound",
            stateIsReadOnly: true,
            inlineScriptRan: false,
            bridgeInIframe: false
        ))
        #expect(window.loads == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aListenerThatThrowsAtOnceCanStillBeStopped() async throws {
        let html = """
        <!doctype html>
        <script>
          (async () => {
            await be.ready;
            const seen = [];
            let threw = false;
            let stop;
            try {
              stop = be.listen("count", value => { seen.push(value); throw new Error("listener"); });
            } catch { threw = true; }
            await be.invoke("click", { direction: "up" });
            if (typeof stop === "function") stop();
            await be.invoke("click", { direction: "up" });
            await be.invoke("report", { text: JSON.stringify({ threw, seen }) });
          })();
        </script>
        """
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(html: html)
        window.contentSecurityPolicy = nil
        window.count = 41
        Desktop.shared.attach(window)
        defer { window.close() }

        let deadline = Date.now.addingTimeInterval(20)
        while window.report == nil, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(window.report == #"{"threw":false,"seen":[41,42]}"#)
    }

    @Test(.timeLimit(.minutes(1)))
    func aHiddenWindowWhoseProcessEndsWhileItLoadsLoadsAgainAtOnce() async throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(html: "<!doctype html><p>loading</p>")
        Desktop.shared.attach(window)
        defer { window.close() }
        // The probe's didLoad() doesn't show it, so it stays hidden.
        window.contentProcessDidEnd()

        let deadline = Date.now.addingTimeInterval(20)
        while window.loads == 0, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(window.loads == 1)
        // The page was loaded again already, so showing the window doesn't load it a second time.
        window.show()
        try await Task.sleep(for: .milliseconds(500))
        #expect(window.loads == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aPageWhoseProcessEndsTooOftenClosesItsBridge() async throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(html: "<!doctype html><p>crashing</p>")
        Desktop.shared.attach(window)
        defer { window.close() }
        window.show()
        for _ in 0 ..< ContentProcessRestarts.limit {
            window.contentProcessDidEnd()
            #expect(window.bridge != nil)
        }
        window.contentProcessDidEnd()
        #expect(window.bridge == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func pagesOfCassettesTalkToTheBackend() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SwiftDuetCassette-\(UUID().uuidString)")
        let pages = directory.appending(path: "Main/pages")
        try FileManager.default.createDirectory(at: pages.appending(path: "assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(Self.page.utf8).write(to: pages.appending(path: "index.html"))
        try Data(Self.script.utf8).write(to: pages.appending(path: "assets/app.js"))
        let file = directory.appending(path: "Main.cassette")
        try CassetteWriter.write(CassetteWriter.sources(in: directory.appending(path: "Main")), to: file)

        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = try ProbeWindow(page: CassettePage(Cassette(contentsOf: file), index: "pages/index.html"))
        window.count = 41
        Desktop.shared.attach(window)
        defer { window.close() }

        let deadline = Date.now.addingTimeInterval(20)
        while window.report == nil, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let text = try #require(window.report, "the page did not report back")
        let report = try JSONDecoder().decode(Report.self, from: Data(text.utf8))
        #expect(report.after == 42)
        #expect(report.inlineScriptRan == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func pagesReadTheQueryTheyStartWith() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SwiftDuetQuery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(#"<!doctype html><script src="query.js?v=2"></script>"#.utf8)
            .write(to: directory.appending(path: "index.html"))
        try Data("""
        (async () => {
          await be.ready;
          const query = new URLSearchParams(location.search);
          await be.invoke("report", { text: JSON.stringify({
            tab: query.get("tab"), debug: query.has("debug"), text: query.get("a b")
          }) });
        })();
        """.utf8).write(to: directory.appending(path: "query.js"))

        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(page: LocalPage(index: directory.appending(path: "index.html"), queryItems: [
            URLQueryItem(name: "tab", value: "general"),
            URLQueryItem(name: "debug", value: nil),
            URLQueryItem(name: "a b", value: "x&y=z+1 é#f"),
        ]))
        Desktop.shared.attach(window)
        defer { window.close() }

        let deadline = Date.now.addingTimeInterval(20)
        while window.report == nil, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let text = try #require(window.report, "the page did not report back")
        #expect(text == #"{"tab":"general","debug":true,"text":"x&y=z+1 é#f"}"#)
    }

    /// Serves files from memory, each after a moment, away from the main actor. The root is HTML.
    private struct DelayedPage: Page {
        let files: [String: Data]

        /// The file at the request's path, or 404, after a moment.
        @concurrent
        func response(to request: PageRequest) async throws -> PageResponse {
            try await Task.sleep(for: .milliseconds(50))
            guard let data = files[request.path] else {
                return .notFound
            }
            let fileExtension = request.path == "/" ? "html" : URL(filePath: request.path).pathExtension
            return PageResponse(data, fileExtension: fileExtension)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func pagesOfProvidersTalkToTheBackend() async throws {
        let provider = DelayedPage(files: [
            "/": Data(Self.page.utf8),
            "/assets/app.js": Data(Self.script.utf8),
        ])
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(page: provider)
        window.count = 41
        Desktop.shared.attach(window)
        defer { window.close() }

        let deadline = Date.now.addingTimeInterval(20)
        while window.report == nil, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let text = try #require(window.report, "the page did not report back")
        let report = try JSONDecoder().decode(Report.self, from: Data(text.utf8))
        #expect(report == Report(
            before: 41,
            after: 42,
            errorType: "FileNotFound",
            stateIsReadOnly: true,
            inlineScriptRan: false,
            bridgeInIframe: false
        ))
        #expect(window.loads == 1)
    }

    /// Answers only after an hour, unless it's cancelled.
    private struct SilentPage: Page {
        /// Waits an hour, and answers 404.
        func response(to request: PageRequest) async throws -> PageResponse {
            try await Task.sleep(for: .seconds(3600))
            return .notFound
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func anotherPageTakesThePlaceOfOneThatWaitsForItsProvider() async throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(page: SilentPage(), size: Size(width: 200, height: 100))
        Desktop.shared.attach(window)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(window.loads == 0)

        window.shownPage = LiteralPage(html: Data("<p>second</p>".utf8))
        window.updatePage()
        let deadline = Date.now.addingTimeInterval(20)
        while window.loads == 0, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(window.loads == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func updatingThePageLoadsOnlyADifferentOne() async throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(page: LiteralPage(html: "<p>first</p>"), size: Size(width: 200, height: 100))
        Desktop.shared.attach(window)
        defer { window.close() }
        try await waitForLoads(window, 1)

        window.shownPage = LiteralPage(html: "<p>first</p>")
        window.updatePage()
        try await Task.sleep(for: .milliseconds(300))
        #expect(window.loads == 1)

        window.shownPage = LiteralPage(html: "<p>second</p>")
        window.updatePage()
        try await waitForLoads(window, 2)
        #expect(window.loads == 2)
    }

    @Test func updatingThePageWhileItIsReadIsAProgrammingError() {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ReentrantPageWindow()
        let errors = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(errors) {
            Desktop.shared.attach(window)
        }
        defer { window.close() }
        #expect(errors.messages == ["ReentrantPageWindow.updatePage() was called while its page was being read"])
        #expect(window.isAttached)
    }

    @Test func aWindowThatDoesNotOverrideItsPageIsAProgrammingError() {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = PagelessWindow()
        let errors = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(errors) {
            Desktop.shared.attach(window)
        }
        defer { window.close() }
        #expect(errors.messages == ["PagelessWindow doesn't override page, so it has no page to show"])
        #expect(window.isAttached)
    }

    @Test func thePageOfAWindowWithoutOneNamesItsClass() throws {
        let page = Window.missingPage(of: "Generic<A & B>")
        let html = try #require(String(data: page.body, encoding: .utf8))
        #expect(html.contains("<code>Generic&lt;A &amp; B&gt;</code> doesn't override <code>page</code>"))
        #expect(page.mimeType == "text/html")
    }

    @Test func theWebViewHasTheWindowsOpacity() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(
            page: LiteralPage(html: "<p>faded</p>"),
            size: Size(width: 200, height: 100),
            configuration: .normal.transparent(true)
        )
        window.webViewOpacity = 0.4
        Desktop.shared.attach(window)
        let webView = try #require(window.native?.webView.webView)
        #expect(webView.alphaValue == 0.4)

        window.webViewOpacity = 0.7
        #expect(webView.alphaValue == 0.7)

        window.close()
        window.webViewOpacity = 0.2
        Desktop.shared.attach(window)
        defer { window.close() }
        #expect(window.native?.webView.webView.alphaValue == 0.2)
    }

    @Test(.timeLimit(.minutes(1)))
    func aBackgroundColorShowsUntilThePageIsDrawn() async throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let dark = Color(red: 30, green: 40, blue: 50)
        let window = ProbeWindow(html: "<p>dark</p>", configuration: .normal.backgroundColor(dark))
        window.webViewOpacity = 0.6
        Desktop.shared.attach(window)
        defer { window.close() }
        let native = try #require(window.native)
        let background = try #require(native.window.backgroundColor.usingColorSpace(.sRGB))
        #expect((background.redComponent * 255).rounded() == 30)
        #expect((background.greenComponent * 255).rounded() == 40)
        #expect((background.blueComponent * 255).rounded() == 50)
        #expect(native.webView.webView.alphaValue == 0)

        try await waitForLoads(window, 1)
        #expect(native.webView.webView.alphaValue == 0)

        window.show()
        try await waitForReveal(of: native, at: 0.6)
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutABackgroundColorTheWebViewIsAlsoConcealed() async throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(html: "<p>white</p>")
        Desktop.shared.attach(window)
        defer { window.close() }
        let native = try #require(window.native)
        #expect(native.webView.webView.alphaValue == 0)

        try await waitForLoads(window, 1)
        window.show()
        try await waitForReveal(of: native, at: 1)
    }

    @Test func aWebViewWithoutABackgroundShowsAtOnce() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(html: "<p>clear</p>", configuration: .normal.transparent(true))
        Desktop.shared.attach(window)
        defer { window.close() }
        #expect(window.native?.webView.webView.alphaValue == 1)
    }

    /// Serves a short HTML page after a second, away from the main actor.
    private struct SlowPage: Page {
        /// The page, after a second.
        @concurrent
        func response(to request: PageRequest) async throws -> PageResponse {
            try await Task.sleep(for: .seconds(1))
            return PageResponse(Data("<p>slow</p>".utf8), fileExtension: "html")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aWindowShownBeforeItsPageLoadsRevealsItOnceDrawn() async throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(page: SlowPage(), size: Size(width: 200, height: 100))
        Desktop.shared.attach(window)
        defer { window.close() }
        let native = try #require(window.native)
        window.show()
        try await Task.sleep(for: .milliseconds(100))
        #expect(window.loads == 0)
        #expect(native.webView.webView.alphaValue == 0)

        try await waitForLoads(window, 1)
        try await waitForReveal(of: native, at: 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func theLocationFollowsThePage() async throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = LocationWindow(page: LiteralPage(html: """
        <!doctype html>
        <script>
          history.pushState(null, "", "second.html");
          location.hash = "part";
        </script>
        """))
        #expect(window.currentLocation == nil)
        Desktop.shared.attach(window)
        let expected = Origin.app.url(path: "/second.html").absoluteString + "#part"
        let deadline = Date.now.addingTimeInterval(20)
        while window.currentLocation?.absoluteString != expected, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(window.locations.first == Origin.app.url(path: "/"))
        #expect(window.locations.contains(Origin.app.url(path: "/second.html")))
        #expect(window.locations.last?.absoluteString == expected)
        #expect(window.currentLocation?.absoluteString == expected)
        window.close()
        #expect(window.currentLocation == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func navigationsThatReachTheCallbackAreGivenToTheWindow() async throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        // Nothing listens on the discard port: a callback is never loaded.
        let url = try #require(URL(string: "http://127.0.0.1:9/callback?code=42#state=7"))
        let callback = try #require(URL(string: "http://127.0.0.1:9/callback"))
        let window = LocationWindow(page: WebSitePage(url: url, callback: callback))
        Desktop.shared.attach(window)
        defer { window.close() }
        let deadline = Date.now.addingTimeInterval(20)
        while window.callbacks.isEmpty, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(window.callbacks == [url])
        #expect(window.locations.isEmpty)
        #expect(window.currentLocation == nil)
        #expect(window.bridge == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func askingTheWebSitesPageIsAProgrammingError() async throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let page = try WebSitePage(url: #require(URL(string: "http://127.0.0.1:9/")))
        let window = ProbeWindow(page: page, size: Size(width: 200, height: 100))
        Desktop.shared.attach(window)
        defer { window.close() }
        let errors = ProgrammingErrorRecorder()
        let error: AskError? = await ProgrammingErrors.$recorder.withValue(errors) {
            do throws(AskError) {
                _ = try await window.sum(a: 1, b: 2)
                return nil
            }
            catch {
                return error
            }
        }
        let problem = "ProbeWindow can't ask the question 'sum': its page is a web site's, which doesn't talk to the "
            + "backend"
        #expect(errors.messages == [problem])
        guard case let .protocolError(message)? = error else {
            Issue.record("expected a protocol error, but received \(String(describing: error))")
            return
        }
        #expect(message == problem)
    }

    private static let dropPage = """
    <!doctype html>
    <html>
    <head>
      <style>
        body { margin: 0 }
        section { position: absolute; top: 0; width: 100px; height: 100px }
      </style>
    </head>
    <body>
      <section data-be-drop="attachments" style="left: 0"><span>attachments</span></section>
      <section data-be-drop="photos" style="left: 200px"></section>
      <script src="drop.js"></script>
    </body>
    </html>
    """

    private static let dropScript = """
    be.answer("activeZone", () => {
      const active = document.querySelectorAll("[data-be-drop-active]");
      return active.length === 1 ? active[0].getAttribute("data-be-drop") : active.length === 0 ? null : "many";
    });
    """

    @Test(.timeLimit(.minutes(1)))
    func thePageHighlightsAndNamesTheDropZoneUnderADragOfFiles() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SwiftDuetDrop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(Self.dropPage.utf8).write(to: directory.appending(path: "index.html"))
        try Data(Self.dropScript.utf8).write(to: directory.appending(path: "drop.js"))

        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = DropProbeWindow(index: directory.appending(path: "index.html"))
        Desktop.shared.attach(window)
        defer { window.close() }
        let deadline = Date.now.addingTimeInterval(20)
        while window.loads == 0 || !window.fileDragMoved(to: Point(x: 50, y: 50)), Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(try await window.activeZone() == "attachments")
        window.fileDragMoved(to: Point(x: 250, y: 50))
        #expect(try await window.activeZone() == "photos")
        window.fileDragMoved(to: Point(x: 150, y: 200))
        #expect(try await window.activeZone() == nil)
        window.fileDragMoved(to: Point(x: 250, y: 50))
        window.fileDragMoved(to: nil)
        #expect(try await window.activeZone() == nil)

        let urls = [URL(fileURLWithPath: "/tmp/a.txt"), URL(fileURLWithPath: "/tmp/b")]
        window.fileDragMoved(to: Point(x: 50, y: 50))
        #expect(window.dropped(.files(urls), at: Point(x: 50, y: 50)))
        // The page answers the drop before the question that follows it, on the same channel.
        #expect(try await window.activeZone() == nil)
        #expect(window.drops.map(\.zone) == ["attachments"])
        #expect(window.drops.map(\.urls) == [urls])

        #expect(window.dropped(.files(urls), at: Point(x: 150, y: 200)))
        _ = try await window.activeZone()
        #expect(window.drops.count == 1)
    }

    /// Waits until `window` has loaded its page `count` times, or 20 seconds have passed.
    private func waitForLoads(_ window: ProbeWindow, _ count: Int) async throws {
        let deadline = Date.now.addingTimeInterval(20)
        while window.loads < count, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Waits until the webview of `native`, whose window was shown, is revealed at `alpha`.
    ///
    /// WebKit draws nothing in a window that can't be seen, such as one on a locked screen, so there the webview stays
    /// concealed, which is checked, and the test is cancelled.
    private func waitForReveal(of native: NativeWindow, at alpha: CGFloat) async throws {
        let webView = native.webView.webView
        let deadline = Date.now.addingTimeInterval(10)
        while webView.alphaValue != alpha, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        if webView.alphaValue != alpha, !native.window.occlusionState.contains(.visible) {
            #expect(webView.alphaValue == 0)
            try Test.cancel("The window can't be seen, so WebKit doesn't draw its page")
        }
        #expect(webView.alphaValue == alpha)
    }

    // MARK: Media

    /// A WAV file of silence, 16-bit mono at 44.1 kHz.
    nonisolated static func wave(seconds: Int) -> Data {
        let rate = 44100
        let size = rate * 2 * seconds
        var data = Data()
        func text(_ text: String) {
            data.append(contentsOf: Array(text.utf8))
        }
        func number(_ value: some FixedWidthInteger) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        text("RIFF")
        number(UInt32(36 + size))
        text("WAVE")
        text("fmt ")
        number(UInt32(16))
        number(UInt16(1))
        number(UInt16(1))
        number(UInt32(rate))
        number(UInt32(rate * 2))
        number(UInt16(2))
        number(UInt16(16))
        text("data")
        number(UInt32(size))
        data.append(Data(count: size))
        return data
    }

    /// A movie in MP4 of 64 by 64 pixels, one frame a second.
    nonisolated static func movie(seconds: Int) async throws -> Data {
        let url = FileManager.default.temporaryDirectory.appending(path: "SwiftDuetMovie-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 64,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64,
            kCVPixelBufferHeightKey as String: 64,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let pool = try #require(adaptor.pixelBufferPool)
        for second in 0 ..< seconds {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(10))
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            let frame = try #require(buffer)
            CVPixelBufferLockBaseAddress(frame, [])
            if let base = CVPixelBufferGetBaseAddress(frame) {
                memset(base, Int32(second * 20), CVPixelBufferGetDataSize(frame))
            }
            CVPixelBufferUnlockBaseAddress(frame, [])
            adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(second), timescale: 1))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(seconds), timescale: 1))
        await writer.finishWriting()
        #expect(writer.status == .completed, "\(String(describing: writer.error))")
        return try Data(contentsOf: url)
    }

    /// A page with a media element, `audio` or `video`, that loads `file`.
    nonisolated static func mediaPage(_ element: String, file: String) -> String {
        #"<!doctype html><\#(element) src="\#(file)" preload="auto" muted></\#(element)><script src="media.js"></script>"#
    }

    /// Plays the page's audio or video for a second once its length is known, then seeks to five seconds before the
    /// end, and reports where it got to.
    nonisolated static let mediaScript = """
    (async () => {
      await be.ready;
      const media = document.querySelector("audio, video");
      const report = details => be.invoke("report", { text: JSON.stringify(details) });
      media.addEventListener("error", () => report({
        error: media.error ? media.error.code : -1,
        reason: media.error ? media.error.message : "",
      }));
      media.addEventListener("seeked", () => report({
        duration: Math.round(media.duration),
        time: Math.round(media.currentTime),
      }), { once: true });
      // It plays for a second first, so that it asks for more than a few bytes at a time.
      const play = () => {
        media.muted = true;
        media.addEventListener("timeupdate", function wait() {
          if (media.currentTime < 1) return;
          media.removeEventListener("timeupdate", wait);
          media.pause();
          media.currentTime = media.duration - 5;
        });
        media.play().catch(error => report({ error: -2, reason: `${error.name}: ${error.message}` }));
      };
      if (media.readyState >= 1) {
        play();
      } else {
        media.addEventListener("loadedmetadata", play, { once: true });
      }
    })();
    """

    /// What ``mediaScript`` reports.
    struct MediaReport: Decodable, Equatable {
        var duration: Int?
        var time: Int?
        var error: Int?
        /// Why the medium failed, or why it couldn't play.
        var reason: String?
    }

    /// What a provider was asked for of a medium, and what it sent, in order.
    private final class PartLog: @unchecked Sendable, Hashable {
        /// A request of a range, and the part that answered it.
        struct Exchange: CustomStringConvertible {
            var asked: Range<Int>
            var sent: Range<Int>

            var description: String {
                "\(asked) → \(sent)"
            }
        }

        private let lock = NSLock()
        private var recorded: [Exchange] = []

        var exchanges: [Exchange] {
            lock.withLock { recorded }
        }

        /// Adds what was asked for, and what was sent.
        func record(asked: Range<Int>, sent: Range<Int>) {
            lock.withLock { recorded.append(Exchange(asked: asked, sent: sent)) }
        }

        /// Whether two logs are the same object.
        static func == (lhs: PartLog, rhs: PartLog) -> Bool {
            lhs === rhs
        }

        /// Hashes the log's identity.
        func hash(into hasher: inout Hasher) {
            hasher.combine(ObjectIdentifier(self))
        }
    }

    /// The most bytes that the media providers of the tests send at once: less than WebKit asks for while it plays, so
    /// the tests see parts shorter than their range.
    nonisolated static let partLimit = 64 << 10

    /// Serves a page that plays a medium of the given element and file, ``mediaScript``, and the medium, a part of at
    /// most ``partLimit`` bytes at a time, and records what it's asked for and what it sends.
    private struct MediaPage: Page {
        let element: String
        let file: String
        let medium: Data
        let log = PartLog()

        /// The page, its script, or the medium or a part of it.
        func response(to request: PageRequest) async throws -> PageResponse {
            switch request.path {
            case "/":
                let page = WebViewTests.mediaPage(element, file: file)
                return .init(Data(page.utf8), mimeType: "text/html")
            case "/media.js":
                return .init(Data(WebViewTests.mediaScript.utf8), fileExtension: "js")
            case "/" + file:
                let type = URL(filePath: file).pathExtension
                guard let range = request.range else {
                    log.record(asked: 0 ..< medium.count, sent: 0 ..< medium.count)
                    return .init(medium, fileExtension: type)
                }
                guard let bytes = range.bytes(in: medium.count) else {
                    return .rangeNotSatisfiable(length: medium.count)
                }
                let part = bytes.prefix(WebViewTests.partLimit)
                log.record(asked: bytes, sent: part)
                return .part(medium.subdata(in: part), at: part.lowerBound, of: medium.count, fileExtension: type)
            default:
                return .notFound
            }
        }
    }

    /// Shows `page` until it reports, and decodes the report of ``mediaScript``.
    private func mediaReport(of page: any Page) async throws -> MediaReport {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(page: page, size: Size(width: 200, height: 100))
        Desktop.shared.attach(window)
        defer { window.close() }

        let deadline = Date.now.addingTimeInterval(20)
        while window.report == nil, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let text = try #require(window.report, "the page did not report back")
        return try JSONDecoder().decode(MediaReport.self, from: Data(text.utf8))
    }

    @Test(.timeLimit(.minutes(1)))
    func audioOfProvidersPlaysAndSeeksAPartAtATime() async throws {
        let provider = MediaPage(element: "audio", file: "sound.wav", medium: Self.wave(seconds: 40))
        let report = try await mediaReport(of: provider)
        #expect(report == MediaReport(duration: 40, time: 35))
        let exchanges = provider.log.exchanges
        #expect(exchanges.allSatisfy { $0.sent.count <= Self.partLimit }, "\(exchanges)")
        let short = exchanges.filter { $0.sent.count < $0.asked.count }
        #expect(!short.isEmpty, "\(exchanges)")
        // The page asks again from where a short part ended.
        #expect(
            short.contains { part in exchanges.contains { $0.asked.lowerBound == part.sent.upperBound } },
            "\(exchanges)"
        )
    }

    @Test(.timeLimit(.minutes(1)))
    func videoOfProvidersPlaysAndSeeks() async throws {
        let provider = try await MediaPage(element: "video", file: "movie.mp4", medium: Self.movie(seconds: 10))
        let report = try await mediaReport(of: provider)
        #expect(report == MediaReport(duration: 10, time: 5))
        let exchanges = provider.log.exchanges
        #expect(exchanges.contains { $0.sent.count < provider.medium.count }, "\(exchanges)")
    }

    @Test(.timeLimit(.minutes(1)))
    func videoOfLocalPagesPlaysAndSeeks() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SwiftDuetMedia-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(Self.mediaPage("video", file: "movie.mp4").utf8).write(to: directory.appending(path: "index.html"))
        try Data(Self.mediaScript.utf8).write(to: directory.appending(path: "media.js"))
        try await Self.movie(seconds: 10).write(to: directory.appending(path: "movie.mp4"))

        let report = try await mediaReport(of: LocalPage(index: directory.appending(path: "index.html")))
        #expect(report == MediaReport(duration: 10, time: 5))
    }

    /// A page that talks to the backend only through the module that `sd-cli generate` generates for `ProbeWindow`.
    private static let moduleScript = """
    import { ProbeWindow } from "./ProbeWindow.js";
    
    await ProbeWindow.ready;
    const before = ProbeWindow.state.count;
    await ProbeWindow.click("up");
    let errorType = "none";
    try { await ProbeWindow.open("/x"); } catch (error) { errorType = error.type; }
    ProbeWindow.answer("sum", (a, b) => a + b);
    ProbeWindow.answer("nothing", () => undefined);
    await ProbeWindow.report(JSON.stringify({ before, after: ProbeWindow.state.count, errorType }));
    """

    @Test(.timeLimit(.minutes(1)))
    func generatedModulesTalkToTheBackend() async throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let generated = Generator(language: .javaScript).generate([sources.path])
        #expect(generated.diagnostics.isEmpty, "\(generated.diagnostics)")
        let module = try #require(generated.files.first { $0.url.lastPathComponent == "ProbeWindow.js" })

        let directory = FileManager.default.temporaryDirectory.appending(path: "SwiftDuetModule-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let html = #"<!doctype html><script type="module" src="app.js"></script>"#
        try Data(html.utf8).write(to: directory.appending(path: "index.html"))
        try Data(Self.moduleScript.utf8).write(to: directory.appending(path: "app.js"))
        try Data(module.contents.utf8).write(to: directory.appending(path: "ProbeWindow.js"))

        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(url: directory.appending(path: "index.html"))
        window.count = 7
        Desktop.shared.attach(window)
        defer { window.close() }

        let deadline = Date.now.addingTimeInterval(20)
        while window.report == nil, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let text = try #require(window.report, "the page did not report back")
        #expect(text == #"{"before":7,"after":8,"errorType":"FileNotFound"}"#)
        #expect(try await window.sum(a: 2, b: 3) == 5)
        #expect(try await window.nothing() == nil)
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["<!doctype html>", ""])
    func windowsWithoutASizeFitTheirPage(doctype: String) async throws {
        let html = doctype + #"<body style="margin:0"><div style="width:320px;height:170px"></div></body>"#
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(html: html)
        Desktop.shared.attach(window)
        defer { window.close() }

        let deadline = Date.now.addingTimeInterval(20)
        while window.loads == 0, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(window.loads == 1)
        #expect(window.sizeWhenLoaded == Size(width: 320, height: 170))
    }

    @Test(.timeLimit(.minutes(1)))
    func aWindowClosedWhileItsPageIsMeasuredFitsItWhenAttachedAgain() async throws {
        let html = #"<!doctype html><body style="margin:0"><div style="width:320px;height:170px"></div></body>"#
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(html: html)
        Desktop.shared.attach(window)
        // A measurement starts, and the window closes before it arrives.
        window.pageDidLoad()
        window.close()

        Desktop.shared.attach(window)
        defer { window.close() }
        let deadline = Date.now.addingTimeInterval(20)
        while window.loads == 0, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(window.sizeWhenLoaded == Size(width: 320, height: 170))
    }

    @Test(.timeLimit(.minutes(1)))
    func aSizeSetWhileThePageIsMeasuredWins() async throws {
        let html = #"<!doctype html><body style="margin:0"><div style="width:320px;height:170px"></div></body>"#
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(html: html)
        Desktop.shared.attach(window)
        defer { window.close() }
        // A measurement starts, and a size is set before it arrives.
        window.pageDidLoad()
        window.size = Size(width: 250, height: 150)
        let deadline = Date.now.addingTimeInterval(20)
        while window.loads < 2, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(window.size == Size(width: 250, height: 150))
    }

    @Test(.timeLimit(.minutes(1)))
    func swiftAsksThePage() async throws {
        let html = """
        <!doctype html>
        <script>
          be.answer("sum", ({ a, b }) => a + b);
          be.answer("later", async () => { await new Promise(done => setTimeout(done, 20)); return "done"; });
          be.answer("nothing", () => {});
          be.answer("broken", () => { throw new RangeError("out of range"); });
          const stop = be.answer("removed", () => true);
          stop();
          let twice = "no error";
          try { be.answer("sum", () => 0); } catch (error) { twice = error.name; }
          be.answer("twice", () => twice);
          be.answer("closure", () => () => true);
          be.answer("circular", () => { const value = {}; value.self = value; return value; });
          be.answer("bare", () => { throw Object.create(null); });
          be.answer("nameless", () => { const error = new Error(); error.name = undefined; error.message = 7; throw error; });
        </script>
        """
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(html: html)
        window.contentSecurityPolicy = nil
        Desktop.shared.attach(window)
        defer { window.close() }

        let deadline = Date.now.addingTimeInterval(20)
        while window.loads == 0, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(try await window.sum(a: 2, b: 3) == 5)
        #expect(try await window.later() == "done")
        #expect(try await window.nothing() == nil)
        #expect(try await window.twice() == "TypeError")

        do {
            _ = try await window.removed()
            Issue.record("expected .noAnswer")
        }
        catch .noAnswer {
        }
        catch {
            Issue.record("expected .noAnswer, got \(error)")
        }

        do {
            _ = try await window.broken()
            Issue.record("expected .failed")
        }
        catch let .failed(type, message) {
            #expect(type == "RangeError")
            #expect(message == "out of range")
        }
        catch {
            Issue.record("expected .failed, got \(error)")
        }

        // Answers that can't be serialised, and errors that can't be described as they are, still answer.
        let failures: [(String, String, String?)] = [
            ("closure", "TypeError", #"the answer to "closure" can't be serialised to JSON"#),
            ("circular", "TypeError", nil),
            ("bare", "Error", "a value that can't be converted to text"),
            ("nameless", "Error", "7"),
        ]
        for (name, expectedType, expectedMessage) in failures {
            do {
                switch name {
                case "closure": _ = try await window.closure()
                case "circular": _ = try await window.circular()
                case "bare": _ = try await window.bare()
                default: _ = try await window.nameless()
                }
                Issue.record("\(name): expected .failed")
            }
            catch let .failed(type, message) {
                #expect(type == expectedType, "\(name)")
                if let expectedMessage {
                    #expect(message == expectedMessage, "\(name)")
                }
            }
            catch {
                Issue.record("\(name): expected .failed, got \(error)")
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func fittingRespectsTheMaximumSize() async throws {
        let html = #"<!doctype html><body style="margin:0"><div style="width:320px;height:170px"></div></body>"#
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(
            html: html,
            configuration: .normal.maximumSize(Size(width: 250, height: 120))
        )
        Desktop.shared.attach(window)
        defer { window.close() }

        let deadline = Date.now.addingTimeInterval(20)
        while window.loads == 0, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(window.sizeWhenLoaded == Size(width: 250, height: 120))
    }

    // MARK: Owners

    @Test func closingAnOwnerClosesItsToolWindowsFirst() {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let log = CloseLog()
        let owner = LoggingWindow("owner", log: log)
        let tool = LoggingWindow("tool", log: log, configuration: .tool(owner: owner))
        let other = LoggingWindow("other", log: log)
        Desktop.shared.attach(owner)
        Desktop.shared.attach(tool)
        Desktop.shared.attach(other)
        defer { other.close() }

        owner.close()
        #expect(log.names == ["tool", "owner"])
        #expect(!tool.isAttached)
        #expect(other.isAttached)
    }

    @Test func closingAToolWindowLeavesItsOwnerOpen() {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let log = CloseLog()
        let owner = LoggingWindow("owner", log: log)
        let tool = LoggingWindow("tool", log: log, configuration: .tool(owner: owner))
        Desktop.shared.attach(owner)
        Desktop.shared.attach(tool)
        defer { owner.close() }

        tool.close()
        #expect(log.names == ["tool"])
        #expect(owner.isAttached)
    }

    @Test func toolWindowsOfTheApplicationOutliveTheOtherWindows() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let log = CloseLog()
        let document = LoggingWindow("document", log: log)
        let tool = LoggingWindow("tool", log: log, configuration: .tool)
        Desktop.shared.attach(document)
        let messages = recording { Desktop.shared.attach(tool) }
        defer { tool.close() }

        document.close()
        #expect(messages.isEmpty)
        #expect(log.names == ["document"])
        #expect(tool.isAttached)
        let panel = try #require(tool.native?.window as? NSPanel)
        #expect(panel.level == .floating)
        #expect(panel.hidesOnDeactivate)
    }

    @Test func toolWindowsDoNotKeepTheApplicationRunning() {
        let document = Window()
        let other = Window()
        let tool = Window(configuration: .tool)
        let owned = Window(configuration: .tool(owner: document))
        #expect(Desktop.isLast(document, remaining: [tool]))
        #expect(Desktop.isLast(document, remaining: []))
        #expect(!Desktop.isLast(document, remaining: [other, tool]))
        #expect(!Desktop.isLast(tool, remaining: [document]))
        // With only tool windows, the last of them counts.
        #expect(!Desktop.isLast(tool, remaining: [owned]))
        #expect(Desktop.isLast(tool, remaining: []))
    }

    @Test func attachingAToolWindowBeforeItsOwnerIsAProgrammingError() {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let log = CloseLog()
        let owner = LoggingWindow("owner", log: log)
        let tool = LoggingWindow("tool", log: log, configuration: .tool(owner: owner))
        let messages = recording { Desktop.shared.attach(tool) }
        defer { tool.close() }

        #expect(messages.count == 1)
        #expect(tool.isAttached)
    }

    @Test(arguments: [AppKitWindowConfiguration.StyleMask.utilityWindow, .hudWindow])
    func panelTitleBarsOnAnOrdinaryWindowAreAProgrammingError(mask: AppKitWindowConfiguration.StyleMask) {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = LoggingWindow(
            "window",
            log: CloseLog(),
            configuration: .normal.appKit { $0.styleMask.insert(mask) }
        )
        let messages = recording { Desktop.shared.attach(window) }
        defer { window.close() }

        #expect(messages.count == 1)
        #expect(window.isAttached)
        #expect(window.native?.window.styleMask.contains([.utilityWindow]) == false)
        #expect(window.native?.window.styleMask.contains([.hudWindow]) == false)
    }

    // MARK: Native windows

    @Test func toolWindowsAreFloatingPanels() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let owner = LoggingWindow("owner", log: CloseLog())
        let tool = LoggingWindow(
            "tool",
            log: CloseLog(),
            configuration: .tool(owner: owner, hud: true)
        )
        Desktop.shared.attach(owner)
        Desktop.shared.attach(tool)
        defer { owner.close() }

        let panel = try #require(tool.native?.window as? NSPanel)
        #expect(panel.styleMask.contains([.titled, .utilityWindow, .hudWindow]))
        #expect(!panel.styleMask.contains(.miniaturizable))
        #expect(panel.level == .floating)
        #expect(panel.hidesOnDeactivate)

        // Tool windows take the click that activates them; ordinary windows keep macOS's convention.
        let toolPage = try #require(tool.native?.webView.webView as? PageWebView)
        #expect(toolPage.acceptsFirstClick)
        #expect(toolPage.acceptsFirstMouse(for: nil))
        let ownerPage = try #require(owner.native?.webView.webView as? PageWebView)
        #expect(!ownerPage.acceptsFirstClick)
    }

    @Test func windowsAppearAtTheirPositions() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let first = LoggingWindow("first", log: CloseLog(), position: .point(Point(x: 100, y: 120)))
        let beside = LoggingWindow("beside", log: CloseLog(), position: .beside(first, .rightTop, spacing: 10))
        let cascaded = LoggingWindow("cascaded", log: CloseLog())
        Desktop.shared.attach(first)
        Desktop.shared.attach(beside)
        Desktop.shared.attach(cascaded)
        defer {
            first.close()
            beside.close()
            cascaded.close()
        }

        #expect(first.position == Point(x: 100, y: 120))
        let firstFrame = try #require(first.native?.frame)
        #expect(beside.position == Point(x: firstFrame.maxX + 10, y: 120))
        let besidePosition = try #require(beside.position)
        #expect(cascaded.position == Point(x: besidePosition.x + 24, y: besidePosition.y + 24))
    }

    @Test func aPositionBesideADetachedWindowIsAProgrammingError() {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let other = LoggingWindow("other", log: CloseLog())
        let window = LoggingWindow("window", log: CloseLog(), position: .beside(other, .belowLeft))
        let messages = recording { Desktop.shared.attach(window) }
        defer { window.close() }

        #expect(messages.count == 1)
        #expect(window.isAttached)
    }

    @Test func windowsAttachedAgainAppearWhereTheyWere() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = LoggingWindow("window", log: CloseLog(), position: .topLeft)
        Desktop.shared.attach(window)
        window.position = Point(x: 140, y: 160)
        window.close()
        #expect(window.position == Point(x: 140, y: 160))

        Desktop.shared.attach(window)
        defer { window.close() }
        #expect(window.position == Point(x: 140, y: 160))
    }

    @Test func transparentPagesHaveNoBackgroundOnlyWithPrivateAPIs() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let opaque = LoggingWindow("opaque", log: CloseLog())
        let transparent = LoggingWindow("transparent", log: CloseLog(), configuration: .normal.transparent(true))
        Desktop.shared.attach(opaque)
        Desktop.shared.attach(transparent)
        defer {
            opaque.close()
            transparent.close()
        }

        let opaqueNative = try #require(opaque.native)
        #expect(opaqueNative.window.isOpaque)
        #expect(opaqueNative.webView.webView.value(forKey: "drawsBackground") as? Bool == true)

        let native = try #require(transparent.native)
        #expect(!native.window.isOpaque)
        #expect(native.window.backgroundColor == .clear)
        #if ApplePrivateAPIs
            // Fails if WebKit stops accepting `drawsBackground` through key-value coding.
            #expect(native.webView.webView.value(forKey: "drawsBackground") as? Bool == false)
        #else
            #expect(native.webView.webView.value(forKey: "drawsBackground") as? Bool == true)
        #endif
    }

    @Test(arguments: [true, false])
    func theWebViewIsInspectableAsTheConfigurationSays(isInspectable: Bool) throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = LoggingWindow("inspected", log: CloseLog(), configuration: .normal.inspectable(isInspectable))
        Desktop.shared.attach(window)
        defer { window.close() }
        let webView = try #require(window.native?.webView.webView)
        if #available(macOS 13.3, *) {
            #expect(webView.isInspectable == isInspectable)
        }
    }

    // MARK: Overlays

    @Test func overlaysAreAboveThePageInTheOrderTheyWereAdded() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(page: LiteralPage(html: "<p>under</p>"), size: Size(width: 200, height: 100))
        Desktop.shared.attach(window)
        defer { window.close() }
        let webView = try #require(window.native?.webView.webView)
        let first = NSView()
        let second = NSView()
        window.addOverlay(first)
        window.addOverlay(second)

        let container = try #require(webView.superview)
        #expect(container.subviews == [webView, first, second])

        // An overlay added again goes to the top.
        window.addOverlay(first)
        #expect(container.subviews == [webView, second, first])
    }

    @Test func overlaysAreMeasuredFromTheTopLeftCornerOfTheContentArea() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(page: LiteralPage(html: "<p>under</p>"), size: Size(width: 200, height: 100))
        Desktop.shared.attach(window)
        defer { window.close() }
        let overlay = NSView(frame: NSRect(x: 10, y: 20, width: 30, height: 40))
        window.addOverlay(overlay)

        // The window's coordinates start at the bottom-left corner of the content area.
        let height = window.size.height
        #expect(overlay.convert(overlay.bounds, to: nil) == NSRect(x: 10, y: height - 60, width: 30, height: 40))
    }

    @Test func clicksOutsideTheOverlaysReachThePage() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(page: LiteralPage(html: "<p>under</p>"), size: Size(width: 200, height: 100))
        Desktop.shared.attach(window)
        defer { window.close() }
        let webView = try #require(window.native?.webView.webView)
        let overlay = NSView(frame: NSRect(x: 10, y: 20, width: 30, height: 40))
        window.addOverlay(overlay)
        let container = try #require(webView.superview)

        /// The view that a click at `point` of the container reaches.
        func hit(_ point: NSPoint) -> NSView? {
            container.hitTest(container.convert(point, to: container.superview))
        }
        #expect(hit(NSPoint(x: 20, y: 30)) === overlay)
        let elsewhere = try #require(hit(NSPoint(x: 150, y: 80)))
        #expect(elsewhere === webView || elsewhere.isDescendant(of: webView))
    }

    @Test func removingOverlaysRemovesOnlyThoseChosen() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(page: LiteralPage(html: "<p>under</p>"), size: Size(width: 200, height: 100))
        Desktop.shared.attach(window)
        defer { window.close() }
        let webView = try #require(window.native?.webView.webView)
        let container = try #require(webView.superview)
        let first = NSView()
        let second = NSView()
        window.addOverlay(first)
        window.addOverlay(second)

        var asked: [NSView] = []
        window.removeOverlays { view in
            asked.append(view)
            return view === first
        }
        #expect(asked == [first, second])
        #expect(first.superview == nil)
        #expect(second.superview === container)

        // By default, every overlay is removed.
        window.removeOverlays()
        #expect(container.subviews == [webView])
    }

    @Test func overlaysAreRemovedWhenTheWindowCloses() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(page: LiteralPage(html: "<p>under</p>"), size: Size(width: 200, height: 100))
        Desktop.shared.attach(window)
        let overlay = NSView()
        window.addOverlay(overlay)
        window.close()
        #expect(overlay.superview == nil)

        Desktop.shared.attach(window)
        defer { window.close() }
        let webView = try #require(window.native?.webView.webView)
        #expect(webView.superview?.subviews == [webView])
    }

    @Test func addingAnOverlayToADetachedWindowIsAProgrammingError() {
        let window = ProbeWindow(page: LiteralPage(html: "<p>detached</p>"))
        let overlay = NSView()
        let messages = recording { window.addOverlay(overlay) }
        #expect(messages == ["ProbeWindow.addOverlay(_:) was called on a window that is not attached"])
        #expect(overlay.superview == nil)
        #expect(recording { window.removeOverlays() }.isEmpty)
    }

    @Test func overlaysAreAboveThePageOverAVisualEffect() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(
            page: LiteralPage(html: "<p>over a material</p>"),
            size: Size(width: 200, height: 100),
            configuration: .normal.appKit {
                $0.visualEffect = .init(material: .sidebar)
                $0.webViewDrawsBackground = false
            }
        )
        Desktop.shared.attach(window)
        defer { window.close() }
        let native = try #require(window.native)
        let webView = native.webView.webView
        let overlay = NSView()
        window.addOverlay(overlay)

        #expect(native.window.contentView is NSVisualEffectView)
        #expect(webView.superview?.superview === native.window.contentView)
        #expect(webView.superview?.subviews == [webView, overlay])
    }

    @Test(.timeLimit(.minutes(1)))
    func windowsOfAGroupShareAWebProcessOnlyWithPrivateAPIs() async throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let group = Desktop.shared.makeWebProcessGroup()
        let size = Size(width: 200, height: 100)
        let first = ProbeWindow(page: LiteralPage(html: Data("<p>first</p>".utf8)), size: size)
        let second = ProbeWindow(page: LiteralPage(html: Data("<p>second</p>".utf8)), size: size)
        let outsider = ProbeWindow(page: LiteralPage(html: Data("<p>outsider</p>".utf8)), size: size)
        Desktop.shared.attach(first, in: group)
        Desktop.shared.attach(second, in: group)
        Desktop.shared.attach(outsider)
        defer {
            first.close()
            second.close()
            outsider.close()
        }
        let windows = [first, second, outsider]
        let deadline = Date.now.addingTimeInterval(20)
        while windows.contains(where: { $0.loads == 0 }), Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(windows.allSatisfy { $0.loads == 1 })
        let processes = windows.map {
            $0.native?.webView.webView.value(forKey: "_webProcessIdentifier") as? Int32
        }
        #expect(processes.allSatisfy { $0 != nil }, "\(processes)")
        // The window outside the group shows that a process is shared only because of the group.
        #expect(processes[2] != processes[0], "\(processes)")
        #if ApplePrivateAPIs
            // Fails if WebKit stops accepting `relatedWebView` through key-value coding, or stops sharing its process.
            #expect(processes[0] == processes[1], "\(processes)")
        #else
            #expect(processes[0] != processes[1], "\(processes)")
        #endif
    }

    @Test(.timeLimit(.minutes(1)))
    func prewarmingStartsAWebProcessWithoutAPage() async throws {
        let process = { (parts: WebViewParts) in
            parts.webView.value(forKey: "_webProcessIdentifier") as? Int32 ?? 0
        }
        let cold = WebViewParts()
        let warm = WebViewParts()
        warm.startWebProcess()
        try await wait { process(warm) != 0 }
        #expect(process(warm) != 0)
        // Fails if WebKit starts the process with the webview, which would make prewarming useless.
        #expect(process(cold) == 0)
        #expect(warm.webView.url == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aPrewarmedWebViewThatNoWindowTakesIsReleasedWithItsProcess() async throws {
        // The one made when the application launched, if it's still there, is kept for longer.
        _ = WebViewParts.takeSpareOrMake()
        WebViewParts.prewarm(keepingFor: 1)
        weak let spare = WebViewParts.spare?.webView
        var process: Int32 = 0
        try await wait {
            process = spare?.value(forKey: "_webProcessIdentifier") as? Int32 ?? 0
            return process != 0
        }
        try #require(process != 0)
        let hasEnded = { kill(process, 0) != 0 && errno == ESRCH }
        #expect(!hasEnded())

        try await wait { spare == nil && hasEnded() }
        #expect(spare == nil)
        #expect(hasEnded())
    }

    /// Nothing is awaited until the windows are attached, so that no window of another suite takes the webview.
    @Test(.timeLimit(.minutes(1)))
    func theNextWindowTakesThePrewarmedWebView() async throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        WebViewParts.prewarm()
        let spare = try #require(WebViewParts.spare?.webView)
        WebViewParts.prewarm()
        #expect(WebViewParts.spare?.webView === spare)

        let first = ProbeWindow(page: LiteralPage(html: Self.countReporter), size: Size(width: 200, height: 100))
        first.contentSecurityPolicy = nil
        first.count = 41
        let second = ProbeWindow(page: LiteralPage(html: Self.countReporter), size: Size(width: 200, height: 100))
        second.contentSecurityPolicy = nil
        Desktop.shared.attach(first)
        #expect(WebViewParts.spare == nil)
        Desktop.shared.attach(second)
        defer {
            first.close()
            second.close()
        }
        #expect(first.native?.webView.webView === spare)
        #expect(second.native?.webView.webView !== spare)
        #expect(spare.frame.size == CGSize(width: 200, height: 100))

        // Each page is served and talks to its own window, and only its load is told.
        try await wait { first.report != nil && second.report != nil && first.loads > 0 && second.loads > 0 }
        #expect(first.report == "41")
        #expect(second.report == "0")
        #expect(first.loads == 1)
        #expect(!spare.canGoBack)
    }

    @Test func framelessWindowsKeepTheKeyboardAndTheMenu() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = LoggingWindow("window", log: CloseLog(), configuration: .normal.frameless(true).minimizable(false))
        Desktop.shared.attach(window)
        defer { window.close() }

        let native = try #require(window.native?.window)
        #expect(!native.styleMask.contains(.titled))
        #expect(native.canBecomeKey)
        #expect(native.canBecomeMain)
        let close = NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let minimize = NSMenuItem(
            title: "Minimize",
            action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m"
        )
        #expect(native.validateMenuItem(close))
        #expect(!native.validateMenuItem(minimize))
    }

    @Test func windowsFollowTheMouseEvenWhenInactive() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = MouseWindow()
        Desktop.shared.attach(window)
        let native = try #require(window.native)
        let view = try #require(native.window.contentView)
        let area = try #require(view.trackingAreas.first { $0.owner === native })
        #expect(area.options.contains([.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect]))
        let event = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: native.window.windowNumber,
            context: nil,
            eventNumber: 0,
            trackingNumber: 0,
            userData: nil
        ))
        // AppKit sends these messages to the tracking area's owner.
        let send = { (name: String) in
            _ = native.perform(NSSelectorFromString(name), with: event)
        }

        // Leaving without having entered isn't reported.
        send("mouseExited:")
        #expect(window.events.isEmpty)

        // Moving in a window that appeared under the mouse counts as entering it, once.
        send("mouseMoved:")
        send("mouseEntered:")
        #expect(window.events == ["enter"])
        send("mouseExited:")
        #expect(window.events == ["enter", "leave"])

        // The window disappears from under the mouse.
        send("mouseEntered:")
        native.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification))
        send("mouseExited:")
        #expect(window.events == ["enter", "leave", "enter", "leave"])

        // A window that closes under the mouse says nothing, and no longer follows it.
        send("mouseEntered:")
        window.close()
        #expect(window.events == ["enter", "leave", "enter", "leave", "enter"])
        #expect(!view.trackingAreas.contains { $0.owner === native })
    }

    @Test func activatingADetachedWindowIsAProgrammingError() {
        let window = MouseWindow()
        let messages = recording { window.activate() }

        #expect(messages.count == 1)
        #expect(!window.isVisible)
    }

    @Test func askingForAttentionInADetachedWindowIsAProgrammingError() {
        let window = MouseWindow()
        let messages = recording {
            window.requestAttention(.critical)
            window.cancelAttentionRequest()
        }

        #expect(messages.count == 1)
    }

    @Test func aHiddenWindowDoesNotAskForAttention() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = LoggingWindow("window", log: CloseLog())
        Desktop.shared.attach(window)
        defer { window.close() }

        // Nothing reaches AppKit, which would bounce the Dock's icon of the tests.
        let messages = recording { window.requestAttention(.critical) }
        #expect(messages.isEmpty)
        #expect(!window.isVisible)
    }

    @Test func minimisingMaximisingOrRestoringADetachedWindowIsAProgrammingError() {
        let window = DisplayStateWindow()
        let messages = recording {
            window.minimize()
            window.maximize()
            window.restore()
            window.enterFullScreen()
            window.exitFullScreen()
        }

        #expect(messages.count == 5)
        #expect(!window.isMinimized)
        #expect(!window.isMaximized)
        #expect(!window.isFullScreen)
    }

    @Test func aHiddenWindowIsNeitherMinimisedNorMaximised() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = DisplayStateWindow()
        Desktop.shared.attach(window)
        defer { window.close() }
        let native = try #require(window.native)
        let frame = native.window.frame

        // Nothing reaches AppKit, which would show the window.
        let messages = recording {
            window.minimize()
            window.maximize()
            window.restore()
            window.enterFullScreen()
            window.exitFullScreen()
        }
        #expect(messages.isEmpty)
        #expect(!native.window.styleMask.contains(.fullScreen))
        #expect(!native.window.isMiniaturized)
        #expect(!native.window.isVisible)
        #expect(native.window.frame == frame)
        #expect(window.events.isEmpty)
    }

    @Test func theDisplayStateIsWhatTheWindowWasLastTold() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = DisplayStateWindow()
        Desktop.shared.attach(window)
        let native = try #require(window.native)

        native.windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification))
        #expect(window.isMinimized)
        #expect(!window.isMaximized)
        #expect(window.events == ["minimize"])

        // The window is small, so it comes back restored.
        native.windowDidDeminiaturize(Notification(name: NSWindow.didDeminiaturizeNotification))
        #expect(!window.isMinimized)
        #expect(!window.isMaximized)
        #expect(window.events == ["minimize", "restore"])

        native.windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification))
        window.close()
        #expect(!window.isMinimized)
    }

    /// Tells the native window what AppKit would, because really entering full screen would take the user's screen.
    @Test func fullScreenIsWhatTheWindowWasLastTold() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = DisplayStateWindow()
        Desktop.shared.attach(window)
        let native = try #require(window.native)
        let size = window.size

        native.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification))
        #expect(!window.isFullScreen)
        // The size and the position are the system's meanwhile.
        window.size = Size(width: 300, height: 150)
        #expect(window.size == size)
        native.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification))
        #expect(window.isFullScreen)
        #expect(window.events == ["enterFullScreen"])

        native.windowWillExitFullScreen(Notification(name: NSWindow.willExitFullScreenNotification))
        #expect(window.isFullScreen)
        native.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification))
        #expect(!window.isFullScreen)
        #expect(window.events == ["enterFullScreen", "exitFullScreen"])
        window.size = Size(width: 300, height: 150)
        #expect(window.size == Size(width: 300, height: 150))

        native.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification))
        window.close()
        #expect(!window.isFullScreen)
    }

    @Test func visualEffectsAreBehindThePage() throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = LoggingWindow("window", log: CloseLog(), configuration: .normal.appKit {
            $0.visualEffect = .init(material: .sidebar, blendingMode: .withinWindow, state: .active)
            $0.webViewDrawsBackground = false
        })
        Desktop.shared.attach(window)
        defer { window.close() }

        let native = try #require(window.native)
        let effect = try #require(native.window.contentView as? NSVisualEffectView)
        #expect(effect.material == .sidebar)
        #expect(effect.blendingMode == .withinWindow)
        #expect(effect.state == .active)
        // The page's container, which holds the webview and the overlays, is the effect's subview.
        #expect(native.webView.webView.superview is PageContainerView)
        #expect(native.webView.webView.superview?.superview === effect)
    }

    @Test func aVisualEffectUnderAnOpaquePageIsAProgrammingError() {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = LoggingWindow("window", log: CloseLog(), configuration: .normal.appKit {
            $0.visualEffect = .init(material: .hudWindow)
        })
        let messages = recording { Desktop.shared.attach(window) }
        defer { window.close() }

        #expect(messages.count == 1)
        #expect(window.native?.window.contentView is NSVisualEffectView)
    }

    @Test(.timeLimit(.minutes(1)))
    func dragRegionsTakeThePressesOutsideTheirControls() async throws {
        let html = #"""
        <!doctype html>
        <body>
          <header data-be-drag><span id="title">Title</span><button id="button">B</button>
            <div data-be-drag="false"><span id="off">Off</span></div></header>
          <p id="outside">Outside</p>
          <script>
            (async () => {
              await be.ready;
              const press = id => {
                const event = new MouseEvent("mousedown", { bubbles: true, cancelable: true, button: 0, detail: 1 });
                document.getElementById(id).dispatchEvent(event);
                return event.defaultPrevented;
              };
              const result = { title: press("title"), button: press("button"), off: press("off"), outside: press("outside") };
              await be.invoke("report", { text: JSON.stringify(result) });
            })();
          </script>
        </body>
        """#
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(html: html)
        window.contentSecurityPolicy = nil
        Desktop.shared.attach(window)
        defer { window.close() }

        let deadline = Date.now.addingTimeInterval(20)
        while window.report == nil, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let text = try #require(window.report, "the page did not report back")
        #expect(text == #"{"title":true,"button":false,"off":false,"outside":false}"#)
    }

    @Test(.timeLimit(.minutes(1)))
    func fileInputsGiveThePageTheChosenFile() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "SwiftDuetInput-\(UUID().uuidString).txt")
        try Data("contents".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let html = #"""
        <!doctype html>
        <body>
          <input id="file" type="file">
          <script>
            document.getElementById("file").onchange = async event => {
              const file = event.target.files[0];
              await be.invoke("report", { text: file.name + ": " + await file.text() });
            };
          </script>
        </body>
        """#
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(html: html)
        window.contentSecurityPolicy = nil
        let dialogs = FakeFileDialogs(replacingThoseOf: window.dialogs)
        Desktop.shared.attach(window)
        defer { window.close() }

        let deadline = Date.now.addingTimeInterval(20)
        while window.loads == 0, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        // Scripts run by the application count as the user's gestures, which a file input needs.
        let webView = try #require(window.native?.webView.webView)
        _ = try await webView.evaluateJavaScript("document.getElementById('file').click()")
        let dialog = try await dialogs.dialog()
        #expect(dialog.request.kind == .openFile)
        dialog.choose([file])

        while window.report == nil, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(window.report == "\(file.lastPathComponent): contents")
    }

    /// A page that reports the count it starts with.
    private static let countReporter = """
    <!doctype html>
    <script>
      be.ready.then(() => be.invoke("report", { text: String(be.state.count) }));
    </script>
    """

    /// Waits up to 20 seconds for `condition`.
    private func wait(until condition: () -> Bool) async throws {
        let deadline = Date.now.addingTimeInterval(20)
        while !condition(), Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aShownWindowLoadsItsPageAgainWhenItsProcessEnds() async throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(html: Self.countReporter)
        window.contentSecurityPolicy = nil
        Desktop.shared.attach(window)
        defer { window.close() }
        try await wait { window.report == "0" && window.loads == 1 }
        window.show()

        let webView = try #require(window.native?.webView)
        webView.webViewWebContentProcessDidTerminate(webView.webView)
        window.count = 3
        try await wait { window.report == "3" && window.loads == 2 }
        #expect(window.report == "3")
        #expect(window.loads == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func aHiddenWindowLoadsItsPageAgainWhenItsShown() async throws {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = ProbeWindow(html: Self.countReporter)
        window.contentSecurityPolicy = nil
        Desktop.shared.attach(window)
        defer { window.close() }
        try await wait { window.report == "0" && window.loads == 1 }

        let webView = try #require(window.native?.webView)
        webView.webViewWebContentProcessDidTerminate(webView.webView)
        window.count = 7
        try await Task.sleep(for: .milliseconds(500))
        #expect(window.loads == 1)
        #expect(window.report == "0")

        window.show()
        try await wait { window.report == "7" && window.loads == 2 }
        #expect(window.report == "7")
        #expect(window.loads == 2)
    }

    /// Runs `body` handling programming errors as in release builds, and returns the errors reported.
    private func recording(_ body: () -> Void) -> [String] {
        let recorder = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(recorder, operation: body)
        return recorder.messages
    }
}

/// A window that stays hidden and doesn't override its page.
final class PagelessWindow: Window {
    init() {
        super.init(size: Size(width: 200, height: 100))
    }

    override func didLoad() {
    }
}

/// A window that stays hidden, without a `Content-Security-Policy`, and records where its page goes.
final class LocationWindow: Window {
    /// The page that ``page`` returns.
    let shownPage: any Page
    /// The addresses given to ``didChangeLocation(to:)``, in order.
    private(set) var locations: [URL] = []
    /// The URLs given to ``didReachCallback(_:)``, in order.
    private(set) var callbacks: [URL] = []

    override var page: any Page {
        shownPage
    }

    init(page: any Page) {
        shownPage = page
        super.init(size: Size(width: 200, height: 100))
        contentSecurityPolicy = nil
    }

    override func didLoad() {
    }

    override func didChangeLocation(to url: URL) {
        locations.append(url)
    }

    override func didReachCallback(_ url: URL) {
        callbacks.append(url)
    }
}

/// A window that stays hidden and updates its page while the page is read.
final class ReentrantPageWindow: Window {
    override var page: any Page {
        updatePage()
        return LiteralPage(html: "")
    }

    init() {
        super.init(size: Size(width: 200, height: 100))
    }

    override func didLoad() {
    }
}

/// A window that stays hidden and records when the mouse enters and leaves it.
final class MouseWindow: Window {
    private(set) var events: [String] = []

    override var page: any Page {
        LiteralPage(html: "")
    }

    init() {
        super.init(size: Size(width: 200, height: 100))
    }

    override func didLoad() {
    }

    override func mouseDidEnter() {
        events.append("enter")
    }

    override func mouseDidLeave() {
        events.append("leave")
    }
}

/// A window that stays hidden and records when it's minimised, maximised, restored, and in and out of full screen.
final class DisplayStateWindow: Window {
    private(set) var events: [String] = []

    override var page: any Page {
        LiteralPage(html: "")
    }

    init() {
        super.init(size: Size(width: 200, height: 100))
    }

    override func didLoad() {
    }

    override func didMinimize() {
        events.append("minimize")
    }

    override func didMaximize() {
        events.append("maximize")
    }

    override func didRestore() {
        events.append("restore")
    }

    override func didEnterFullScreen() {
        events.append("enterFullScreen")
    }

    override func didExitFullScreen() {
        events.append("exitFullScreen")
    }
}

/// The names of the windows that closed, in order.
@MainActor
final class CloseLog {
    var names: [String] = []
}

/// A window that stays hidden and adds its name to a ``CloseLog`` when it closes.
final class LoggingWindow: Window {
    override var page: any Page {
        LiteralPage(html: "")
    }

    private let name: String
    private let log: CloseLog

    init(
        _ name: String,
        log: CloseLog,
        position: WindowPosition = .cascade,
        configuration: WindowConfiguration = .normal
    ) {
        self.name = name
        self.log = log
        super.init(
            size: Size(width: 200, height: 100),
            position: position,
            configuration: configuration
        )
    }

    override func didLoad() {
    }

    override func didClose() {
        log.names.append(name)
    }
}
