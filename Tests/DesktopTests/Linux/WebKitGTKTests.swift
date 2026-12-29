@testable import SwiftDuet
import CGTK
import Foundation
import Testing

/// An argument of a method of ``PageWindow``.
enum Direction: String, Codable {
    case up
    case down
}

/// An error of a method of ``PageWindow``.
struct FileNotFound: Error {
}

/// A window whose page reports what it does.
@Exposed
final class PageWindow: Window {
    /// The page that ``page`` returns.
    var shownPage: any Page

    override var page: any Page {
        shownPage
    }

    init(
        page: any Page,
        title: String = "",
        size: Size? = nil,
        position: WindowPosition = .cascade,
        configuration: WindowConfiguration = .normal
    ) {
        shownPage = page
        super.init(title: title, size: size, position: position, configuration: configuration)
    }

    convenience init(url: URL, size: Size? = nil) {
        self.init(page: LocalPage(index: url), size: size)
    }

    @Tell var count = 0

    /// What the page reported, in order.
    private(set) var reports: [String] = []
    /// How many times the page loaded.
    private(set) var loads = 0
    /// The size of the window when the page last loaded.
    private(set) var sizeWhenLoaded: Size?
    /// The addresses given to ``didChangeLocation(to:)``, in order.
    private(set) var locations: [URL] = []
    /// The URLs given to ``didReachCallback(_:)``, in order.
    private(set) var callbacks: [URL] = []

    @Invocable func click(direction: Direction) {
        count += direction == .up ? 1 : -1
    }

    @Invocable func open(path: String) throws {
        throw FileNotFound()
    }

    @Invocable func report(text: String) {
        reports.append(text)
    }

    @Ask func sum(a: Int, b: Int) async throws(AskError) -> Int
    @Ask func nothing() async throws(AskError) -> String?
    @Ask func missing() async throws(AskError) -> Bool
    @Ask func broken() async throws(AskError) -> Bool

    /// Keeps the window hidden.
    override func didLoad() {
        loads += 1
        sizeWhenLoaded = size
    }

    /// Records the new address.
    override func didChangeLocation(to url: URL) {
        locations.append(url)
    }

    /// Records the URL that reached the callback.
    override func didReachCallback(_ url: URL) {
        callbacks.append(url)
    }
}

extension ScreenTests {
    /// Runs real pages in WebKitGTK (not shown) and checks what they report back.
    @MainActor
    @Suite(.serialized, .enabled(if: Session.hasScreen, "GTK needs a display"))
    struct WebKitGTKTests {
        // MARK: Support

        /// Attaches a window that shows `page`, passes it to `body`, and closes it.
        private func withWindow<Result>(
            _ page: any Page,
            size: Size? = Size(width: 400, height: 300),
            contentSecurityPolicy: String? = nil,
            configuration: WindowConfiguration = .normal,
            _ body: (PageWindow) async throws -> Result
        ) async throws -> Result {
            Session.prepare()
            let window = PageWindow(page: page, size: size, configuration: configuration)
            window.contentSecurityPolicy = contentSecurityPolicy
            Desktop.shared.attach(window)
            defer { window.close() }
            return try await body(window)
        }

        /// A literal page with the given HTML.
        private func literal(_ html: String) -> any Page {
            LiteralPage(html: Data(("<!doctype html>" + html).utf8))
        }

        /// Waits until the page has reported `count` times, and returns the last report, or `nil`, with an issue, if
        /// the page doesn't.
        private func report(of window: PageWindow, number count: Int = 1) async -> String? {
            guard await wait(until: { window.reports.count >= count }) else {
                Issue.record("the page reported \(window.reports), and loaded \(window.loads) times")
                return nil
            }
            return window.reports[count - 1]
        }

        // MARK: The bridge

        /// What the page of ``pageTalksToTheBackend()`` found.
        struct Report: Decodable, Equatable {
            var before: Int
            var after: Int
            var errorType: String
            var stateIsReadOnly: Bool
            var inlineScriptRan: Bool
            var bridgeInIframe: Bool
            var origin: String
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
            origin: location.origin,
          };
          await be.invoke("report", { text: JSON.stringify(report) });
        })();
        """

        @Test func pageTalksToTheBackend() async throws {
            let directory = FileManager.default.temporaryDirectory.appending(path: "SwiftDuetPage-\(UUID().uuidString)")
            try FileManager.default.createDirectory(
                at: directory.appending(path: "assets"),
                withIntermediateDirectories: true
            )
            defer { try? FileManager.default.removeItem(at: directory) }
            try Data(Self.page.utf8).write(to: directory.appending(path: "index.html"))
            try Data(Self.script.utf8).write(to: directory.appending(path: "assets/app.js"))

            Session.prepare()
            let window = PageWindow(
                url: directory.appending(path: "index.html"),
                size: Size(width: 400, height: 300)
            )
            window.count = 41
            Desktop.shared.attach(window)
            defer { window.close() }

            let text = try #require(await report(of: window))
            let report = try JSONDecoder().decode(Report.self, from: Data(text.utf8))
            #expect(report == Report(
                before: 41,
                after: 42,
                errorType: "FileNotFound",
                stateIsReadOnly: true,
                inlineScriptRan: false,
                bridgeInIframe: false,
                origin: "be://be.localhost"
            ))
            #expect(await wait { window.loads == 1 })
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

        @Test func pagesOfProvidersTalkToTheBackend() async throws {
            let provider = DelayedPage(files: [
                "/": Data(Self.page.utf8),
                "/assets/app.js": Data(Self.script.utf8),
            ])
            Session.prepare()
            let window = PageWindow(page: provider, size: Size(width: 400, height: 300))
            window.count = 41
            Desktop.shared.attach(window)
            defer { window.close() }

            let text = try #require(await report(of: window))
            let report = try JSONDecoder().decode(Report.self, from: Data(text.utf8))
            #expect(report == Report(
                before: 41,
                after: 42,
                errorType: "FileNotFound",
                stateIsReadOnly: true,
                inlineScriptRan: false,
                bridgeInIframe: false,
                origin: "be://be.localhost"
            ))
            #expect(await wait { window.loads == 1 })
        }

        /// Answers only after an hour, unless it's cancelled.
        private struct SilentPage: Page {
            /// Waits an hour, and answers 404.
            func response(to request: PageRequest) async throws -> PageResponse {
                try await Task.sleep(for: .seconds(3600))
                return .notFound
            }
        }

        @Test func anotherPageTakesThePlaceOfOneThatWaitsForItsProvider() async throws {
            try await withWindow(SilentPage()) { window in
                try await Task.sleep(for: .milliseconds(300))
                #expect(window.loads == 0)
                window.shownPage = literal("<p>second</p>")
                window.updatePage()
                #expect(await wait { window.loads == 1 })
            }
        }

        // MARK: Media

        /// Why the media tests don't run.
        static let mediaIsUnsupported: Comment =
            "WebKitGTK plays media only from blob, data, file, http and https URLs, not from SwiftDuet's scheme"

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

        /// A page with a muted video element that loads `sound.wav`, which a page may play without a gesture of the
        /// user's.
        nonisolated static let mediaPage =
            #"<!doctype html><video src="sound.wav" preload="auto" muted></video><script src="media.js"></script>"#

        /// Plays the sound for a second once its length is known, then seeks to five seconds before the end, and
        /// reports where it got to.
        nonisolated static let mediaScript = """
        (async () => {
          await be.ready;
          const media = document.querySelector("video");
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

        /// The most bytes that the media provider of the tests sends at once, so the tests see parts shorter than their
        /// range.
        nonisolated static let partLimit = 64 << 10

        /// Serves ``mediaPage``, ``mediaScript`` and a sound of 40 seconds, a part of at most ``partLimit`` bytes at a
        /// time, and records what it's asked for and what it sends.
        private struct MediaPage: Page {
            let sound = WebKitGTKTests.wave(seconds: 40)
            let log = PartLog()

            /// The page, its script, or the sound or a part of it.
            func response(to request: PageRequest) async throws -> PageResponse {
                switch request.path {
                case "/":
                    return .init(Data(WebKitGTKTests.mediaPage.utf8), mimeType: "text/html")
                case "/media.js":
                    return .init(Data(WebKitGTKTests.mediaScript.utf8), fileExtension: "js")
                case "/sound.wav":
                    guard let range = request.range else {
                        log.record(asked: 0 ..< sound.count, sent: 0 ..< sound.count)
                        return .init(sound, fileExtension: "wav")
                    }
                    guard let bytes = range.bytes(in: sound.count) else {
                        return .rangeNotSatisfiable(length: sound.count)
                    }
                    let part = bytes.prefix(WebKitGTKTests.partLimit)
                    log.record(asked: bytes, sent: part)
                    return .part(sound.subdata(in: part), at: part.lowerBound, of: sound.count, fileExtension: "wav")
                default:
                    return .notFound
                }
            }
        }

        @Test(.disabled(Self.mediaIsUnsupported))
        func audioOfProvidersPlaysAndSeeksAPartAtATime() async throws {
            let provider = MediaPage()
            let text = try await withWindow(provider) { window in
                await report(of: window)
            }
            let report = try JSONDecoder().decode(MediaReport.self, from: Data(#require(text).utf8))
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

        @Test(.disabled(Self.mediaIsUnsupported))
        func audioOfLocalPagesPlaysAndSeeks() async throws {
            let directory = FileManager.default.temporaryDirectory
                .appending(path: "SwiftDuetMedia-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            try Data(Self.mediaPage.utf8).write(to: directory.appending(path: "index.html"))
            try Data(Self.mediaScript.utf8).write(to: directory.appending(path: "media.js"))
            try Self.wave(seconds: 40).write(to: directory.appending(path: "sound.wav"))

            let text = try await withWindow(LocalPage(index: directory.appending(path: "index.html"))) { window in
                await report(of: window)
            }
            let report = try JSONDecoder().decode(MediaReport.self, from: Data(#require(text).utf8))
            #expect(report == MediaReport(duration: 40, time: 35))
        }

        @Test func changesReachThePageInOrder() async throws {
            let page = literal("""
            <script>
              const seen = [];
              be.listen("count", count => {
                seen.push(count);
                if (count === 3) be.invoke("report", { text: seen.join() });
              });
              be.ready.then(() => be.invoke("report", { text: "ready" }));
            </script>
            """)
            try await withWindow(page) { window in
                #expect(await report(of: window) == "ready")
                window.count = 1
                window.count = 2
                window.count = 3
                #expect(await report(of: window, number: 2) == "0,1,2,3")
            }
        }

        @Test func swiftAsksThePage() async throws {
            let page = literal("""
            <script>
              be.answer("sum", ({ a, b }) => a + b);
              be.answer("nothing", () => {});
              be.answer("broken", () => { throw new RangeError("out of range"); });
              be.ready.then(() => setTimeout(() => be.invoke("report", { text: "answered" }), 500));
            </script>
            """)
            // The questions wait for the page.
            let tasks = try await withWindow(page) { window in
                let sum = Task.immediate { try await window.sum(a: 2, b: 3) }
                let nothing = Task.immediate { try await window.nothing() }
                let missing = Task.immediate { try await window.missing() }
                let broken = Task.immediate { try await window.broken() }
                #expect(await report(of: window) == "answered")
                return (sum: sum, nothing: nothing, missing: missing, broken: broken)
            }
            #expect(try await tasks.sum.value == 5)
            #expect(try await tasks.nothing.value == nil)
            await #expect(throws: AskError.self) { try await tasks.missing.value }
            await #expect(throws: AskError.self) { try await tasks.broken.value }
        }

        // MARK: Pages

        @Test func anotherPageTakesThePlaceOfTheFirst() async throws {
            let first = literal("<script>be.ready.then(() => be.invoke('report', { text: 'first' }))</script>")
            let second = literal(
                "<script>be.ready.then(() => be.invoke('report', { text: 'second ' + be.state.count }))</script>"
            )
            try await withWindow(first) { window in
                #expect(await report(of: window) == "first")
                window.count = 7
                window.shownPage = second
                window.updatePage()
                #expect(await report(of: window, number: 2) == "second 7")
                #expect(await wait { window.loads == 2 })
            }
        }

        @Test(arguments: ["<!doctype html>", ""])
        func windowsWithoutASizeFitTheirPage(doctype: String) async throws {
            let html = doctype + #"<body style="margin:0"><div style="width:320px;height:170px"></div></body>"#
            try await withWindow(LiteralPage(html: Data(html.utf8)), size: nil) { window in
                #expect(await wait { window.loads == 1 })
                let size = try #require(window.sizeWhenLoaded)
                // A point may not be a whole number of pixels.
                #expect(abs(size.width - 320) <= 1 && abs(size.height - 170) <= 1, "\(size)")
            }
        }

        @Test func thePageFillsTheContentArea() async throws {
            let page = literal("""
            <script>
              const tell = () => be.invoke("report", { text: innerWidth + "x" + innerHeight });
              be.ready.then(() => { tell(); addEventListener("resize", tell); });
            </script>
            """)
            try await withWindow(page) { window in
                // GTK lays out a window, and its page, only once it's shown.
                #expect(await wait { window.loads == 1 })
                window.show()
                #expect(await wait { window.reports.last == "400x300" }, "\(window.reports)")
                window.size = Size(width: 520, height: 360)
                #expect(await wait { window.reports.last == "520x360" }, "\(window.reports)")
            }
        }

        @Test func filesAreServedByTheRulesOfTheServer() async throws {
            let page = literal("""
            <script>
              (async () => {
                const statuses = [];
                for (const path of ["/", "/nope", "/..%5cx", "/%2e%2e/x"]) {
                  const answer = await fetch(path);
                  statuses.push(answer.status + " " + answer.headers.get("content-type"));
                }
                const post = await fetch("/", { method: "POST" });
                statuses.push(post.status);
                await be.invoke("report", { text: statuses.join("; ") });
              })();
            </script>
            """)
            try await withWindow(page) { window in
                let text = "text/plain; charset=utf-8"
                #expect(await report(of: window)
                    == "200 text/html; charset=utf-8; 404 \(text); 404 \(text); 404 \(text); 405")
            }
        }

        @Test(arguments: [true, false])
        func theWebViewIsInspectableAsTheConfigurationSays(isInspectable: Bool) async throws {
            try await withWindow(literal("<p>"), configuration: .normal.inspectable(isInspectable)) { window in
                let view = try #require(window.native?.webView.view)
                let enabled = GTKThread.sync {
                    webkit_settings_get_enable_developer_extras(webkit_web_view_get_settings(view.view)) != 0
                }
                #expect(enabled == isInspectable)
            }
        }

        @Test func aWindowThatClosesBeforeItsWebViewExistsStaysClosed() async throws {
            Session.prepare()
            let window = PageWindow(page: literal("<p>"), size: Size(width: 200, height: 100))
            Desktop.shared.attach(window)
            window.close()
            _ = await wait(atMost: .seconds(3)) { false }
            #expect(window.loads == 0)
            #expect(!window.isAttached)
        }

        // MARK: Web process groups

        @Test func desktopKeepsAGroupWhileItHasWindows() async throws {
            Session.prepare()
            let group = Desktop.shared.makeWebProcessGroup()
            let isKept = { Desktop.shared.webProcessGroups.contains { $0 === group } }
            #expect(!isKept())
            let first = PageWindow(page: literal("<p>first"), size: Size(width: 200, height: 100))
            let second = PageWindow(page: literal("<p>second"), size: Size(width: 200, height: 100))
            Desktop.shared.attach(first, in: group)
            Desktop.shared.attach(second, in: group)
            #expect(Desktop.shared.webProcessGroups.count { $0 === group } == 1)
            first.close()
            #expect(isKept())
            second.close()
            #expect(!isKept())
            // A window attached again without a group is in none.
            Desktop.shared.attach(second)
            defer { second.close() }
            #expect(!isKept())
        }

        /// A page that reports when it's ready, then invokes a method again and again for 3 seconds, and reports the
        /// longest round trip, in milliseconds.
        private static let roundTrips = """
        <script>be.ready.then(async () => {
          be.invoke("report", { text: "ready" });
          let longest = 0;
          const end = performance.now() + 3000;
          while (performance.now() < end) {
            const start = performance.now();
            await be.invoke("click", { direction: "up" });
            longest = Math.max(longest, performance.now() - start);
          }
          be.invoke("report", { text: String(longest) });
        });</script>
        """

        /// A page that runs a script for 1.5 seconds once it's ready, and then reports.
        private static let longScript = """
        <script>be.ready.then(() => {
          const end = Date.now() + 1500;
          while (Date.now() < end) {}
          be.invoke("report", { text: "done" });
        });</script>
        """

        @Test(arguments: [true, false])
        func aLongScriptHoldsUpOnlyThePagesOfItsGroup(inOneGroup: Bool) async throws {
            Session.prepare()
            let group = Desktop.shared.makeWebProcessGroup()
            let attach = { (window: Window) in
                window.contentSecurityPolicy = nil
                if inOneGroup {
                    Desktop.shared.attach(window, in: group)
                }
                else {
                    Desktop.shared.attach(window)
                }
            }
            let waiting = PageWindow(page: literal(Self.roundTrips), size: Size(width: 200, height: 100))
            attach(waiting)
            defer { waiting.close() }
            #expect(await report(of: waiting) == "ready")
            let busy = PageWindow(page: literal(Self.longScript), size: Size(width: 200, height: 100))
            attach(busy)
            defer { busy.close() }
            #expect(await report(of: busy) == "done")
            let longest = try #require(await report(of: waiting, number: 2).flatMap(Double.init))
            if inOneGroup {
                #expect(longest >= 1000, "the pages didn't share a process: the longest round trip took \(longest) ms")
            }
            else {
                #expect(longest < 1000, "the pages shared a process: the longest round trip took \(longest) ms")
            }
        }

        // MARK: Navigation

        @Test func movingWithinThePageKeepsTheBridge() async throws {
            let page = literal("""
            <a id="link" href="#section">section</a><p id="section">
            <script>
              let tells = 0;
              be.listen("count", () => { tells += 1; });
              be.ready.then(() => {
                document.getElementById("link").click();
                location.hash = "other";
                history.pushState({}, "", "?pushed");
                setTimeout(() => be.invoke("report", { text: "moved" }), 500);
              });
              be.answer("sum", ({ a, b }) => {
                be.invoke("report", { text: tells + " " + location.search + location.hash });
                return a + b;
              });
            </script>
            """)
            try await withWindow(page) { window in
                #expect(await report(of: window) == "moved")
                let sum = Task.immediate { try await window.sum(a: 1, b: 1) }
                #expect(await report(of: window, number: 2) == "1 ?pushed")
                #expect(window.loads == 1)
                sum.cancel()
            }
        }

        @Test func reloadingSaysHelloAgain() async throws {
            let page = literal("""
            <script>
              be.ready.then(() => be.invoke("report", { text: location.hash + " " + be.state.count }));
            </script>
            """)
            try await withWindow(page) { window in
                #expect(await report(of: window) == " 0")
                window.count = 5
                let view = try #require(window.native?.webView.view)
                GTKThread.post {
                    view.evaluate("location.reload()")
                }
                #expect(await report(of: window, number: 2) == " 5")
                #expect(await wait { window.loads == 2 })
            }
        }

        @Test func otherOriginsOpenInTheSystem() async throws {
            let page = literal("""
            <a id="link" href="https://example.com/link">link</a>
            <a id="blank" href="https://example.com/blank" target="_blank">blank</a>
            <script>
              be.ready.then(() => {
                document.getElementById("link").click();
                setTimeout(() => document.getElementById("blank").click(), 300);
                setTimeout(() => open("be://be.localhost/own"), 600);
                setTimeout(() => be.invoke("report", { text: location.href }), 1200);
              });
            </script>
            """)
            try await withWindow(page) { window in
                var opened: [String] = []
                let webView = try #require(window.native?.webView)
                webView.openExternally = { opened.append($0.absoluteString) }
                #expect(await report(of: window) == "be://be.localhost/")
                #expect(opened == ["https://example.com/link", "https://example.com/blank"], "\(opened)")
                #expect(window.loads == 1)
            }
        }

        @Test func scriptsGoingToAnotherOriginOpenInTheSystem() async throws {
            let page = literal("""
            <script>
              be.answer("sum", ({ a, b }) => a + b);
              be.ready.then(() => {
                location.href = "https://example.com/script";
                setTimeout(() => be.invoke("report", { text: location.href }), 1000);
              });
            </script>
            """)
            try await withWindow(page) { window in
                var opened: [String] = []
                let webView = try #require(window.native?.webView)
                webView.openExternally = { opened.append($0.absoluteString) }
                #expect(await report(of: window) == "be://be.localhost/")
                #expect(opened == ["https://example.com/script"])
                // The page stays, with the bridge.
                #expect(try await window.sum(a: 1, b: 2) == 3)
                #expect(window.loads == 1)
            }
        }

        @Test func theLocationFollowsThePage() async throws {
            Session.prepare()
            let window = PageWindow(page: literal("""
            <script>
              history.pushState(null, "", "second.html");
              location.hash = "part";
            </script>
            """), size: Size(width: 200, height: 100))
            window.contentSecurityPolicy = nil
            #expect(window.currentLocation == nil)
            Desktop.shared.attach(window)
            let expected = Origin.app.url(path: "/second.html").absoluteString + "#part"
            #expect(await wait { window.currentLocation?.absoluteString == expected }, "\(window.locations)")
            #expect(window.locations.first == Origin.app.url(path: "/"))
            #expect(window.locations.contains(Origin.app.url(path: "/second.html")))
            #expect(window.locations.last?.absoluteString == expected)
            window.close()
            #expect(window.currentLocation == nil)
        }

        @Test func navigationsThatReachTheCallbackAreGivenToTheWindow() async throws {
            // Nothing listens on the discard port: a callback is never loaded.
            let url = try #require(URL(string: "http://127.0.0.1:9/callback?code=42#state=7"))
            let callback = try #require(URL(string: "http://127.0.0.1:9/callback"))
            try await withWindow(WebSitePage(url: url, callback: callback)) { window in
                #expect(await wait { !window.callbacks.isEmpty })
                #expect(window.callbacks == [url])
                #expect(window.locations.isEmpty)
                #expect(window.currentLocation == nil)
                #expect(window.bridge == nil)
            }
        }

        @Test func askingTheWebSitesPageIsAProgrammingError() async throws {
            let page = try WebSitePage(url: #require(URL(string: "http://127.0.0.1:9/")))
            try await withWindow(page) { window in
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
                let problem = "PageWindow can't ask the question 'sum': its page is a web site's, which doesn't talk "
                    + "to the backend"
                #expect(errors.messages == [problem])
                guard case let .protocolError(message)? = error else {
                    Issue.record("expected a protocol error, but received \(String(describing: error))")
                    return
                }
                #expect(message == problem)
            }
        }

        @Test func framesOfOtherOriginsCannotTalkToTheBackend() async throws {
            // The frame tries the handler, which it shouldn't see, and the event that `be.js` sends, which it can't
            // reach, and tells the page when it's done.
            let frame = """
            <!doctype html><script>
              const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.be;
              const message = JSON.stringify({ t: "invoke", id: 1, name: "report", args: { text: "frame" } });
              if (handler) handler.postMessage(message);
              try { top.document.dispatchEvent(new CustomEvent("swiftduet-message", { detail: message })); } catch {}
              parent.postMessage("tried", "*");
            </script>
            """
            let source = "data:text/html," + (frame.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
            let page = literal("""
            <iframe src="\(source)"></iframe>
            <script>
              addEventListener("message", event => {
                if (event.data === "tried") setTimeout(() => be.invoke("report", { text: "tried" }), 500);
              });
            </script>
            """)
            try await withWindow(page) { window in
                #expect(await report(of: window) == "tried")
                #expect(window.reports == ["tried"])
            }
        }

        // MARK: Prewarming

        /// The address of the `WebKitWebView` that no window has taken yet, or `nil` if there's none.
        private var spare: Int? {
            GTKThread.sync {
                WebKitView.spare.map { Int(bitPattern: $0.view) }
            }
        }

        /// The address of the `WebKitWebView` of an attached window.
        private func webView(of window: PageWindow) -> Int? {
            window.native.map { Int(bitPattern: $0.webView.view.view) }
        }

        @Test func prewarmingStartsAWebProcessWithoutAPage() async throws {
            Session.prepare()
            let others = webProcesses()
            let make: @Sendable () -> WebKitView = {
                WebKitView(drawsBackground: true, relatedTo: nil) { _ in }
            }
            let cold = GTKThread.sync(make)
            let warm = GTKThread.sync {
                WebKitView.prewarm()
                return make()
            }
            defer {
                GTKThread.post(to: cold) { $0.tearDown() }
            }
            #expect(await wait { !webProcesses().isSubset(of: others) })
            let started = webProcesses().subtracting(others)
            // Fails if WebKit starts the process with the webview, which would make the script useless.
            #expect(started.count == 1)
            #expect(GTKThread.sync { webkit_web_view_get_uri(warm.view) == nil })

            GTKThread.post(to: warm) { $0.tearDown() }
            #expect(await wait { webProcesses().isDisjoint(with: started) })
        }

        @Test func aPrewarmedWebViewThatNoWindowTakesIsReleasedWithItsProcess() async throws {
            Session.prepare()
            let others = webProcesses()
            GTKThread.sync { WebKitView.prewarm(keepingFor: 1) }
            #expect(await wait { !webProcesses().isSubset(of: others) })
            let started = webProcesses().subtracting(others)
            #expect(spare != nil)

            #expect(await wait { spare == nil && webProcesses().isDisjoint(with: started) })
        }

        /// `exit` runs WebKit's destructors on a thread that isn't GTK's.
        @Test func theProcessExitsAfterItsLastWebViewIsGone() async {
            await #expect(processExitsWith: .success) {
                GTKThread.sync { WebKitView.prewarm(keepingFor: 0.5) }
                _ = await wait { !webProcesses().isEmpty }
                _ = await wait { webProcesses().isEmpty }
                exit(EXIT_SUCCESS)
            }
        }

        /// Nothing is awaited until the windows are attached, so that no other window takes the webview.
        @Test func theNextWindowTakesThePrewarmedWebView() async throws {
            Session.prepare()
            GTKThread.sync { WebKitView.prewarm() }
            let prewarmed = try #require(spare)
            GTKThread.sync { WebKitView.prewarm() }
            #expect(spare == prewarmed)

            let page = literal("""
            <script>be.ready.then(() => be.invoke("report", { text: String(be.state.count) }));</script>
            """)
            let first = PageWindow(page: page, size: Size(width: 200, height: 100))
            first.contentSecurityPolicy = nil
            first.count = 41
            let second = PageWindow(page: page, size: Size(width: 200, height: 100))
            second.contentSecurityPolicy = nil
            Desktop.shared.attach(first)
            #expect(spare == nil)
            Desktop.shared.attach(second)
            defer {
                first.close()
                second.close()
            }
            #expect(webView(of: first) == prewarmed)
            #expect(webView(of: second) != prewarmed)

            // Each page is served and talks to its own window, and only its load is told.
            #expect(await report(of: first) == "41")
            #expect(await report(of: second) == "0")
            #expect(await wait { first.loads > 0 && second.loads > 0 })
            #expect(first.loads == 1)
            #expect(first.locations == second.locations)
            let view = try #require(first.native?.webView.view)
            #expect(GTKThread.sync { webkit_web_view_can_go_back(view.view) == 0 })
        }
    }
}
