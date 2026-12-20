@testable import SwiftDuet
import Foundation
import Testing

struct ServingTests {
    /// A temporary directory with an app inside `root` and a secret file outside it.
    final class Fixture {
        let base: URL
        let root: URL

        init() throws {
            base = FileManager.default.temporaryDirectory.appending(path: "SwiftDuetTests-\(UUID().uuidString)")
            root = base.appending(path: "app")
            let manager = FileManager.default
            try manager.createDirectory(at: root.appending(path: "assets"), withIntermediateDirectories: true)
            try Data("<p>index</p>".utf8).write(to: root.appending(path: "index.html"))
            try Data("let a = 1".utf8).write(to: root.appending(path: "assets/main.js"))
            try Data("x".utf8).write(to: root.appending(path: "assets/a b.css"))
            try Data("secret".utf8).write(to: base.appending(path: "secret.txt"))
            if SymbolicLinks.canBeMade {
                try manager.createSymbolicLink(
                    at: root.appending(path: "leak"),
                    withDestinationURL: base.appending(path: "secret.txt")
                )
                try manager.createSymbolicLink(
                    at: root.appending(path: "alias.js"),
                    withDestinationURL: root.appending(path: "assets/main.js")
                )
            }
        }

        deinit {
            try? FileManager.default.removeItem(at: base)
        }

        var directory: LocalDirectory {
            .init(root: root)
        }

        /// What a `.local` page of the app serves.
        var content: SchemeResponse.Content {
            .page(LocalPage(index: root.appending(path: "index.html")))
        }
    }

    @Test func resolvesFilesInsideTheRoot() throws {
        let fixture = try Fixture()
        let directory = fixture.directory
        #expect(directory
            .resolve(percentEncodedPath: "/index.html") == .file(directory.root.appending(path: "index.html")))
        #expect(directory
            .resolve(percentEncodedPath: "/assets/a%20b.css") ==
            .file(directory.root.appending(path: "assets/a b.css")))
        #expect(directory
            .resolve(percentEncodedPath: "/./assets//main.js") ==
            .file(directory.root.appending(path: "assets/main.js")))
    }

    @Test(.enabled(if: SymbolicLinks.canBeMade, "Windows makes symbolic links only with Developer Mode"))
    func linksLeadToTheirFileInsideTheRootAndNotOutside() throws {
        let fixture = try Fixture()
        let directory = fixture.directory
        #expect(directory
            .resolve(percentEncodedPath: "/alias.js") == .file(directory.root.appending(path: "assets/main.js")))
        #expect(directory.resolve(percentEncodedPath: "/leak") == .forbidden)
    }

    @Test(arguments: [
        "/../secret.txt",
        "/assets/../../secret.txt",
        "/%2e%2e/secret.txt",
        "/assets%2f..%2f..%2fsecret.txt",
        "/a%00b",
    ])
    func refusesPathsThatLeaveTheRoot(path: String) throws {
        let fixture = try Fixture()
        #expect(fixture.directory.resolve(percentEncodedPath: path) == .forbidden)
    }

    /// Names that Windows doesn't take as they're written: they'd lead to another file, to a stream, or to a device.
    @Test(arguments: [
        "/..%5csecret.txt",
        "/assets%5c..%5c..%5csecret.txt",
        "/%5c%5cserver%5cshare",
        "/C:",
        "/C:%5cWindows%5cwin.ini",
        "/index.html::$DATA",
        "/index.html.",
        "/index.html%20",
        "/NUL",
        "/nul.txt",
        "/assets/con",
        "/Com1.js",
    ])
    func refusesNamesThatMeanSomethingElseOnWindows(path: String) throws {
        let fixture = try Fixture()
        #if os(Windows)
            #expect(fixture.directory.resolve(percentEncodedPath: path) == .forbidden)
        #else
            #expect(fixture.directory.resolve(percentEncodedPath: path) == .notFound)
        #endif
    }

    @Test func missingFilesAndDirectoriesAreNotFound() throws {
        let fixture = try Fixture()
        #expect(fixture.directory.resolve(percentEncodedPath: "/nope.html") == .notFound)
        #expect(fixture.directory.resolve(percentEncodedPath: "/assets") == .notFound)
        #expect(fixture.directory.resolve(percentEncodedPath: "/") == .notFound)
    }

    /// The response to a request for `path`, at the application's origin.
    private func respond(
        to path: String,
        method: String = "GET",
        range: String? = nil,
        content: SchemeResponse.Content,
        contentSecurityPolicy: String? = nil
    ) async throws -> SchemeResponse {
        try await respond(
            to: URL(string: "\(Origin.app)" + path),
            method: method,
            range: range,
            content: content,
            contentSecurityPolicy: contentSecurityPolicy
        )
    }

    /// The response to a request for `url`, at once or from the page's provider.
    private func respond(
        to url: URL?,
        method: String?,
        range: String? = nil,
        content: SchemeResponse.Content,
        contentSecurityPolicy: String? = nil
    ) async throws -> SchemeResponse {
        let answer = SchemeResponse.answer(
            url: url,
            method: method,
            range: range,
            content: content,
            contentSecurityPolicy: contentSecurityPolicy
        )
        switch answer {
        case let .now(response):
            return response
        case let .later(pending):
            return try #require(await pending.response(windowName: "ServingTests"))
        }
    }

    /// Whether a request for `path` is answered without waiting for a provider.
    private func isAnsweredAtOnce(_ path: String, method: String = "GET", content: SchemeResponse.Content) -> Bool {
        let answer = SchemeResponse.answer(
            url: URL(string: "\(Origin.app)" + path),
            method: method,
            range: nil,
            content: content,
            contentSecurityPolicy: nil
        )
        switch answer {
        case .now:
            return true
        default:
            return false
        }
    }

    @Test func servesFilesWithTypesAndPolicy() async throws {
        let fixture = try Fixture()
        let content = fixture.content
        let html = try await respond(to: "/index.html", content: content, contentSecurityPolicy: "script-src 'self'")
        #expect(html.statusCode == 200)
        #expect(html.headers["Content-Type"] == "text/html; charset=utf-8")
        #expect(html.headers["Content-Security-Policy"] == "script-src 'self'")
        #expect(html.body == Data("<p>index</p>".utf8))

        let script = try await respond(
            to: "/assets/main.js",
            content: content,
            contentSecurityPolicy: "script-src 'self'"
        )
        #expect(script.headers["Content-Type"] == "text/javascript; charset=utf-8")
        #expect(script.headers["Content-Security-Policy"] == nil)

        let noPolicy = try await respond(to: "/index.html", content: content)
        #expect(noPolicy.headers["Content-Security-Policy"] == nil)

        #expect(try await respond(to: "/nope", content: content).statusCode == 404)
        #expect(try await respond(to: "/../secret.txt", content: content).statusCode == 403)
        #expect(try await respond(to: "/index.html", method: "POST", content: content).statusCode == 405)

        // A `HEAD` doesn't read the file, so its length isn't sent.
        let head = try await respond(to: "/index.html", method: "HEAD", content: content)
        #expect(head.statusCode == 200)
        #expect(head.body.isEmpty)
        #expect(head.headers["Content-Length"] == nil)
        #expect(head.headers["Content-Type"] == "text/html; charset=utf-8")
    }

    @Test func requestsWithoutAMethodAreGets() async throws {
        let fixture = try Fixture()
        let response = try await respond(
            to: URL(string: "\(Origin.app)/index.html"),
            method: nil,
            content: fixture.content
        )
        #expect(response.statusCode == 200)
        #expect(response.body == Data("<p>index</p>".utf8))
    }

    @Test func servesLiteralPagesAtTheRootOnly() async throws {
        let content = SchemeResponse.Content.page(LiteralPage(html: Data("<p>hi</p>".utf8)))
        let page = try await respond(to: "/", content: content, contentSecurityPolicy: "x")
        #expect(page.statusCode == 200)
        #expect(page.headers["Content-Security-Policy"] == "x")
        #expect(try await respond(to: "/other", content: content).statusCode == 404)
    }

    // MARK: Overrides

    /// Answers `/receipt.json`, and the part of it that's asked for, and leaves every other request to the page.
    @Sendable private static func receipt(_ request: PageRequest) async throws -> PageResponse? {
        guard request.path == "/receipt.json" else {
            return nil
        }
        let receipt = Data("[1.5]".utf8)
        guard let bytes = request.range?.bytes(in: receipt.count) else {
            return PageResponse(receipt, fileExtension: "json")
        }
        return .part(receipt[bytes], at: bytes.lowerBound, of: receipt.count, fileExtension: "json")
    }

    @Test func overridesAnswerBeforeThePage() async throws {
        let fixture = try Fixture()
        let pages: [any Page] = [
            LiteralPage(html: "<p>hi</p>", overrides: Self.receipt),
            LiteralPage(html: Data("<p>hi</p>".utf8), overrides: Self.receipt),
            LocalPage(index: fixture.root.appending(path: "index.html"), overrides: Self.receipt),
        ]
        for page in pages {
            let content = try #require(PageSource(page, windowName: "W")).content
            let whole = try await respond(to: "/receipt.json?copy=2", content: content)
            #expect(whole.statusCode == 200)
            #expect(whole.headers["Content-Type"] == "application/json; charset=utf-8")
            #expect(whole.body == Data("[1.5]".utf8))
            let part = try await respond(to: "/receipt.json", range: "bytes=1-3", content: content)
            #expect(part.statusCode == 206)
            #expect(part.body == Data("1.5".utf8))
            // The requests that they leave go on to the page.
            #expect(try await respond(to: "/missing.json", content: content).statusCode == 404)
        }
    }

    @Test func overridesReplaceWhatThePageHas() async throws {
        let fixture = try Fixture()
        let replace: @Sendable (PageRequest) async throws -> PageResponse? = { request in
            request.path == "/" || request.path == "/assets/main.js" ? PageResponse(status: 410) : nil
        }
        let literal = SchemeResponse.Content.page(LiteralPage(html: "<p>hi</p>", overrides: replace))
        #expect(try await respond(to: "/", content: literal).statusCode == 410)
        let local = SchemeResponse.Content.page(
            LocalPage(index: fixture.root.appending(path: "index.html"), overrides: replace)
        )
        #expect(try await respond(to: "/assets/main.js", content: local).statusCode == 410)
        #expect(try await respond(to: "/index.html", content: local).body == Data("<p>index</p>".utf8))
    }

    @Test func overridesThatThrowAreServerErrors() async throws {
        let content = SchemeResponse.Content.page(LiteralPage(html: "<p>hi</p>") { _ in
            throw CocoaError(.fileReadUnknown)
        })
        #expect(try await respond(to: "/", content: content).statusCode == 500)
    }

    @Test func overridesDoNotMakePagesDifferent() {
        let index = URL(filePath: "/app/index.html")
        let pages: [(AnyHashable, AnyHashable)] = [
            (AnyHashable(LiteralPage(html: "a")), AnyHashable(LiteralPage(html: "a", overrides: Self.receipt))),
            (AnyHashable(LocalPage(index: index)), AnyHashable(LocalPage(index: index, overrides: Self.receipt))),
        ]
        for (plain, overridden) in pages {
            #expect(plain == overridden)
            #expect(plain.hashValue == overridden.hashValue)
        }
        #expect(LiteralPage(html: "a") != LiteralPage(html: "b"))
        #expect(LiteralPage(Data("a".utf8), mimeType: "text/plain") != LiteralPage(html: "a"))
    }

    // MARK: Hosts

    @Test func otherHostsAreNotFound() async throws {
        let fixture = try Fixture()
        let response = try await respond(
            to: URL(string: "\(Origin.app.scheme)://other.localhost/index.html"),
            method: "GET",
            content: fixture.content
        )
        #expect(response.statusCode == 404)
    }

    // MARK: Providers

    /// Serves responses kept in memory, by path.
    private struct MemoryPage: Page {
        var responses: [String: PageResponse]

        /// The response kept for the request's path, or 404.
        func response(to request: PageRequest) async throws -> PageResponse {
            responses[request.path] ?? .notFound
        }
    }

    /// Fails to answer every request.
    private struct FailingPage: Page {
        struct Failure: Error {
        }

        /// Throws ``Failure``.
        func response(to request: PageRequest) async throws -> PageResponse {
            throw Failure()
        }
    }

    /// Answers only after a minute, unless it's cancelled.
    private struct SlowPage: Page {
        /// Waits a minute, and answers 404.
        func response(to request: PageRequest) async throws -> PageResponse {
            try await Task.sleep(for: .seconds(60))
            return .notFound
        }
    }

    /// Records an issue if it's ever asked for anything.
    private struct UnexpectedPage: Page {
        /// Records an issue, and answers 404.
        func response(to request: PageRequest) async throws -> PageResponse {
            Issue.record("the provider was asked for \(request.url)")
            return .notFound
        }
    }

    /// The ranges that a provider was asked for, in order.
    private final class RangeLog: @unchecked Sendable, Hashable {
        private let lock = NSLock()
        private var recorded: [PageRange?] = []

        var ranges: [PageRange?] {
            lock.withLock { recorded }
        }

        /// Adds a range.
        func record(_ range: PageRange?) {
            lock.withLock { recorded.append(range) }
        }

        /// Whether two logs are the same object.
        static func == (lhs: RangeLog, rhs: RangeLog) -> Bool {
            lhs === rhs
        }

        /// Hashes the log's identity.
        func hash(into hasher: inout Hasher) {
            hasher.combine(ObjectIdentifier(self))
        }
    }

    /// Serves `data` at every path, answering ranges with parts of at most `limit` bytes, and records the ranges it's
    /// asked for.
    private struct RangePage: Page {
        let data: Data
        var limit = Int.max
        let log = RangeLog()

        /// The whole data, or a part of it.
        func response(to request: PageRequest) async throws -> PageResponse {
            log.record(request.range)
            guard let range = request.range else {
                return .init(data, fileExtension: "wav")
            }
            guard let bytes = range.bytes(in: data.count) else {
                return .rangeNotSatisfiable(length: data.count)
            }
            let part = bytes.prefix(limit)
            return .part(data.subdata(in: part), at: part.lowerBound, of: data.count, fileExtension: "wav")
        }
    }

    @Test func servesWhatTheProviderAnswers() async throws {
        let script = Data("let a = 1".utf8)
        let content = SchemeResponse.Content.page(MemoryPage(responses: [
            "/": PageResponse(Data("<p>index</p>".utf8), mimeType: "text/html"),
            "/assets/a b.js": PageResponse(script, fileExtension: "js"),
            "/gone": PageResponse(Data("gone".utf8), mimeType: "text/plain", status: 410),
        ]))
        #expect(!isAnsweredAtOnce("/", content: content))

        let html = try await respond(to: "/", content: content, contentSecurityPolicy: "script-src 'self'")
        #expect(html.statusCode == 200)
        #expect(html.headers["Content-Type"] == "text/html; charset=utf-8")
        #expect(html.headers["Content-Security-Policy"] == "script-src 'self'")
        #expect(html.headers["Content-Length"] == "12")
        #expect(html.headers["Accept-Ranges"] == nil)
        #expect(html.body == Data("<p>index</p>".utf8))

        let found = try await respond(to: "/assets/a%20b.js", content: content, contentSecurityPolicy: "x")
        #expect(found.statusCode == 200)
        #expect(found.headers["Content-Type"] == "text/javascript; charset=utf-8")
        #expect(found.headers["Content-Security-Policy"] == nil)
        #expect(found.body == script)

        let gone = try await respond(to: "/gone", content: content)
        #expect(gone.statusCode == 410)
        #expect(gone.reason == "Gone")

        let missing = try await respond(to: "/nope", content: content)
        #expect(missing.statusCode == 404)
        #expect(missing.body == Data("404 Not Found".utf8))
    }

    @Test(arguments: ["text/html; charset=utf-8", "Text/HTML", " text/html ;charset=iso-8859-1"])
    func htmlOfAnyFormGetsThePolicy(type: String) async throws {
        let content = SchemeResponse.Content.page(MemoryPage(responses: [
            "/": PageResponse(Data("<p>hi</p>".utf8), mimeType: type),
        ]))
        let response = try await respond(to: "/", content: content, contentSecurityPolicy: "x")
        #expect(response.headers["Content-Security-Policy"] == "x")
        let expectedType = type.contains(";") ? type : type + "; charset=utf-8"
        #expect(response.headers["Content-Type"] == expectedType)
    }

    @Test func headRequestsToProvidersHaveNoBody() async throws {
        let content = SchemeResponse.Content.page(MemoryPage(responses: [
            "/": PageResponse(Data("<p>index</p>".utf8), mimeType: "text/html"),
        ]))
        let head = try await respond(to: "/", method: "HEAD", content: content)
        #expect(head.statusCode == 200)
        #expect(head.body.isEmpty)
        #expect(head.headers["Content-Length"] == "12")
    }

    /// Answers a `HEAD` without reading, and records the methods it's asked with.
    private struct HeadAwarePage: Page {
        let methods = MethodLog()

        /// An empty body for a `HEAD`, the content for a `GET`.
        func response(to request: PageRequest) async throws -> PageResponse {
            methods.record(request.method)
            let body = request.method == .head ? Data() : Data("<p>index</p>".utf8)
            return .init(body, mimeType: "text/html")
        }
    }

    /// The methods that a provider was asked with, in order.
    private final class MethodLog: @unchecked Sendable, Hashable {
        private let lock = NSLock()
        private var recorded: [PageRequest.Method] = []

        var methods: [PageRequest.Method] {
            lock.withLock { recorded }
        }

        /// Adds a method.
        func record(_ method: PageRequest.Method) {
            lock.withLock { recorded.append(method) }
        }

        /// Whether two logs are the same object.
        static func == (lhs: MethodLog, rhs: MethodLog) -> Bool {
            lhs === rhs
        }

        /// Hashes the log's identity.
        func hash(into hasher: inout Hasher) {
            hasher.combine(ObjectIdentifier(self))
        }
    }

    @Test func providersMayAnswerHeadRequestsWithoutReading() async throws {
        let provider = HeadAwarePage()
        let content = SchemeResponse.Content.page(provider)
        let head = try await respond(to: "/", method: "HEAD", content: content)
        #expect(head.statusCode == 200)
        #expect(head.body.isEmpty)
        #expect(head.headers["Content-Length"] == nil)
        #expect(head.headers["Content-Type"] == "text/html; charset=utf-8")

        let get = try await respond(to: "/", content: content)
        #expect(get.headers["Content-Length"] == "12")
        #expect(provider.methods.methods == [.head, .get])
    }

    @Test func providersAreAskedOnlyForGetsToTheApplicationsOrigin() async throws {
        let content = SchemeResponse.Content.page(UnexpectedPage())
        #expect(isAnsweredAtOnce("/", method: "POST", content: content))
        #expect(try await respond(to: "/", method: "POST", content: content).statusCode == 405)
        let otherHost = try await respond(
            to: URL(string: "\(Origin.app.scheme)://other.localhost/"),
            method: "GET",
            content: content
        )
        #expect(otherHost.statusCode == 404)
    }

    @Test func errorsOfProvidersAreServerErrors() async throws {
        let response = try await respond(to: "/", content: .page(FailingPage()))
        #expect(response.statusCode == 500)
        #expect(response.body == Data("500 Internal Server Error".utf8))
    }

    /// Responses that can't be sent: statuses outside 200–299 and 400–599, and ranges that don't fit their status or
    /// their content.
    static let unsendableResponses: [PageResponse] = {
        var partWithAnotherStatus = PageResponse.part(Data("ab".utf8), at: 0, of: 10, mimeType: "text/plain")
        partWithAnotherStatus.status = 200
        var unsatisfiableWithAnotherStatus = PageResponse.rangeNotSatisfiable(length: 10)
        unsatisfiableWithAnotherStatus.status = 404
        return [
            PageResponse(Data("moved".utf8), mimeType: "text/plain", status: 302),
            PageResponse(Data(), mimeType: "text/plain", status: 100),
            PageResponse(Data(), mimeType: "text/plain", status: 600),
            PageResponse(Data(), mimeType: "text/plain", status: -1),
            PageResponse(Data("ab".utf8), mimeType: "text/plain", status: 206),
            partWithAnotherStatus,
            unsatisfiableWithAnotherStatus,
            PageResponse.part(Data(), at: 0, of: 10, mimeType: "text/plain"),
            PageResponse.part(Data("ab".utf8), at: 9, of: 10, mimeType: "text/plain"),
            PageResponse.part(Data("ab".utf8), at: -1, of: nil, mimeType: "text/plain"),
            PageResponse.rangeNotSatisfiable(length: -1),
        ]
    }()

    @Test(arguments: unsendableResponses)
    func responsesThatCantBeSentAreProgrammingErrors(response: PageResponse) async throws {
        let content = SchemeResponse.Content.page(MemoryPage(responses: ["/": response]))
        let recorder = ProgrammingErrorRecorder()
        let sent = try await ProgrammingErrors.$recorder.withValue(recorder) {
            try await respond(to: "/", content: content)
        }
        #expect(sent.statusCode == 500)
        #expect(recorder.messages.count == 1)
    }

    /// Responses that read more than a request of a range wants, or that don't answer the range as it asked.
    static let responsesThatDontFitTheRange: [(String?, PageResponse)] = [
        ("bytes=0-99", PageResponse(Data(count: 1000), mimeType: "audio/wav")),
        ("bytes=10-19", .part(Data(count: 10), at: 5, of: 1000, mimeType: "audio/wav")),
        ("bytes=10-19", .part(Data(count: 20), at: 10, of: 1000, mimeType: "audio/wav")),
        ("bytes=10-19", .part(Data(count: 20), at: 10, of: nil, mimeType: "audio/wav")),
        ("bytes=990-", .part(Data(count: 20), at: 990, of: 1000, mimeType: "audio/wav")),
        ("bytes=-5", .part(Data(count: 5), at: 995, of: nil, mimeType: "audio/wav")),
        ("bytes=-0", .part(Data(count: 5), at: 0, of: 1000, mimeType: "audio/wav")),
        ("bytes=0-9", .part(Data(count: 5), at: 0, of: 3, mimeType: "audio/wav")),
        ("bytes=0-9", .part(Data(count: 5), at: 0, of: -1, mimeType: "audio/wav")),
        ("bytes=0-9", .part(Data(count: 5), at: 0, of: .min, mimeType: "audio/wav")),
        ("bytes=0-9", .rangeNotSatisfiable(length: 1000)),
        (nil, .rangeNotSatisfiable(length: 1000)),
    ]

    @Test(arguments: responsesThatDontFitTheRange)
    func responsesThatDontFitTheRangeAreProgrammingErrors(range: String?, response: PageResponse) async throws {
        let content = SchemeResponse.Content.page(MemoryPage(responses: ["/sound.wav": response]))
        let recorder = ProgrammingErrorRecorder()
        let sent = try await ProgrammingErrors.$recorder.withValue(recorder) {
            try await respond(to: "/sound.wav", range: range, content: content)
        }
        #expect(sent.statusCode == 500)
        #expect(recorder.messages.count == 1, "\(recorder.messages)")
    }

    /// Responses to a request of a range that read no more than it wants.
    static let responsesThatFitTheRange: [(String, PageResponse, Int)] = [
        ("bytes=10-19", .part(Data(count: 10), at: 10, of: 1000, mimeType: "audio/wav"), 206),
        ("bytes=10-19", .part(Data(count: 4), at: 10, of: nil, mimeType: "audio/wav"), 206),
        ("bytes=990-5000", .part(Data(count: 10), at: 990, of: 1000, mimeType: "audio/wav"), 206),
        ("bytes=-200", .part(Data(count: 200), at: 800, of: 1000, mimeType: "audio/wav"), 206),
        ("bytes=0-", .part(Data(count: 64), at: 0, of: nil, mimeType: "audio/wav"), 206),
        ("bytes=1000-", .rangeNotSatisfiable(length: 1000), 416),
        ("bytes=0-9", .notFound, 404),
    ]

    @Test(arguments: responsesThatFitTheRange)
    func responsesThatFitTheRangeAreSent(range: String, response: PageResponse, status: Int) async throws {
        let content = SchemeResponse.Content.page(MemoryPage(responses: ["/sound.wav": response]))
        let recorder = ProgrammingErrorRecorder()
        let sent = try await ProgrammingErrors.$recorder.withValue(recorder) {
            try await respond(to: "/sound.wav", range: range, content: content)
        }
        #expect(sent.statusCode == status)
        #expect(recorder.messages.isEmpty, "\(recorder.messages)")
    }

    @Test(.timeLimit(.minutes(1)))
    func providersAreNotAnsweredOnceCancelled() async throws {
        let answer = SchemeResponse.answer(
            url: URL(string: "\(Origin.app)/"),
            method: "GET",
            range: nil,
            content: .page(SlowPage()),
            contentSecurityPolicy: nil
        )
        guard case let .later(pending) = answer else {
            Issue.record("a request for a provider was answered at once")
            return
        }
        let task = Task {
            await pending.response(windowName: "ServingTests")
        }
        task.cancel()
        #expect(await task.value == nil)
    }

    @Test func requestsDecodeTheirPathAndQuery() throws {
        let request = try PageRequest(url: #require(URL(string: "\(Origin.app)/assets/a%20b.css?v=2&debug")))
        #expect(request.path == "/assets/a b.css")
        #expect(request.queryItems == [URLQueryItem(name: "v", value: "2"), URLQueryItem(name: "debug", value: nil)])
        #expect(request.range == nil)
        #expect(try PageRequest(url: #require(URL(string: "\(Origin.app)"))).path == "/")
        #expect(try PageRequest(url: #require(URL(string: "\(Origin.app)/"))).queryItems.isEmpty)
    }

    @Test func responsesTakeTheirTypeFromTheExtension() {
        #expect(PageResponse(Data(), fileExtension: "JS").mimeType == "text/javascript")
        #expect(PageResponse(Data(), fileExtension: "unknown-extension").mimeType == "application/octet-stream")
        #expect(PageResponse(status: 403) == PageResponse(
            Data("403 Forbidden".utf8),
            mimeType: "text/plain",
            status: 403
        ))
        let part = PageResponse.part(Data("ab".utf8), at: 4, of: 10, fileExtension: "mp4")
        #expect(part.status == 206)
        #expect(part.mimeType == "video/mp4")
        #expect(part.contentRange == .part(offset: 4, length: 10))
        #expect(PageResponse.rangeNotSatisfiable(length: 10).status == 416)
    }

    /// A page that starts where it's told.
    private struct StartingPage: Page {
        let startPath: String

        func response(to request: PageRequest) async throws -> PageResponse {
            .notFound
        }
    }

    @Test func pagesStartAtTheirStartPath() throws {
        #expect(try #require(PageSource(LiteralPage(html: "<p>a</p>"), windowName: "W")).url == Origin.app
            .url(path: "/"))
        let local = try #require(PageSource(LocalPage(index: URL(filePath: "/app/main page.html")), windowName: "W"))
        #expect(local.url == Origin.app.url(path: "/main page.html"))
        #expect(local.url.path(percentEncoded: true) == "/main%20page.html")
        let other = try #require(PageSource(StartingPage(startPath: "/start/here.html"), windowName: "W"))
        #expect(other.url == Origin.app.url(path: "/start/here.html"))
    }

    @Test func aStartPathWithoutASlashIsAProgrammingError() throws {
        let recorder = ProgrammingErrorRecorder()
        let source = ProgrammingErrors.$recorder.withValue(recorder) {
            PageSource(StartingPage(startPath: "here.html"), windowName: "W")
        }
        #expect(try #require(source).url == Origin.app.url(path: "/"))
        #expect(recorder.messages.count == 1)
    }

    /// A page that starts at its index file with a query.
    private struct QueryPage: Page {
        let startQueryItems: [URLQueryItem]

        var startPath: String {
            "/index.html"
        }

        func response(to request: PageRequest) async throws -> PageResponse {
            .notFound
        }
    }

    @Test func pagesStartWithTheirQuery() throws {
        let items = [
            URLQueryItem(name: "tab", value: "general"),
            URLQueryItem(name: "debug", value: nil),
            URLQueryItem(name: "a b", value: "x&y=z+1 é#f"),
        ]
        let encoded = "tab=general&debug&a%20b=x%26y%3Dz%2B1%20%C3%A9%23f"
        let pages: [any Page] = [
            QueryPage(startQueryItems: items),
            LocalPage(index: URL(filePath: "/app/index.html"), queryItems: items),
        ]
        for page in pages {
            let source = try #require(PageSource(page, windowName: "W"))
            #expect(source.url.absoluteString == "\(Origin.app)/index.html?\(encoded)")
            // The page receives the items as they were given.
            #expect(PageRequest(url: source.url).queryItems == items)
            #expect(PageRequest(url: source.url).path == "/index.html")
        }
        let literal = try #require(PageSource(LiteralPage(html: "<p>a</p>", queryItems: items), windowName: "W"))
        #expect(literal.url.absoluteString == "\(Origin.app)/?\(encoded)")
        let literalData = LiteralPage(html: Data("<p>a</p>".utf8), queryItems: items)
        #expect(literalData.startQueryItems == items)
        // Without items, the URL has no `?`.
        let plain = try #require(PageSource(LocalPage(index: URL(filePath: "/app/index.html")), windowName: "W"))
        #expect(plain.url.absoluteString == "\(Origin.app)/index.html")
        #expect(plain.url.query == nil)
    }

    @Test func externalPagesStartWithTheQueryOfTheirURL() throws {
        let url = try #require(URL(string: "http://localhost:5173/index.html?tab=general&debug"))
        #expect(try #require(PageSource(ExternalPage(url: url), windowName: "W")).url == url)
    }

    @Test func webSitePagesHaveNoBridgeAndFollowTheWeb() throws {
        let url = try #require(URL(string: "https://example.com/oauth/authorize?client_id=app"))
        let callback = try #require(URL(string: "myapp://oauth"))
        let source = try #require(PageSource(WebSitePage(url: url, callback: callback), windowName: "W"))
        #expect(source.url == url)
        #expect(!source.hasBridge)
        #expect(source.rules == NavigationPolicy.Rules(
            origin: Origin(scheme: "https", host: "example.com", port: nil),
            allowsWebOrigins: true,
            callback: callback
        ))
        #expect(try #require(PageSource(ExternalPage(url: url), windowName: "W")).hasBridge)
        #expect(try #require(PageSource(LiteralPage(html: "<p>a</p>"), windowName: "W")).hasBridge)
    }

    @Test(arguments: ["myapp://oauth", "file:///tmp/index.html", "https:///path"])
    func webSitePagesNeedAWebURLWithAHost(text: String) throws {
        let url = try #require(URL(string: text))
        let recorder = ProgrammingErrorRecorder()
        let source = ProgrammingErrors.$recorder.withValue(recorder) {
            PageSource(WebSitePage(url: url), windowName: "W")
        }
        #expect(source == nil)
        #expect(recorder.messages == [
            "W: a web site's page needs an http or https URL with a host, but received \(url)",
        ])
    }

    @Test func aStartPathWithAQueryIsAProgrammingError() throws {
        let recorder = ProgrammingErrorRecorder()
        let source = ProgrammingErrors.$recorder.withValue(recorder) {
            PageSource(StartingPage(startPath: "/index.html?tab=general"), windowName: "W")
        }
        #expect(try #require(source).url == Origin.app.url(path: "/index.html"))
        #expect(recorder.messages.count == 1)
    }

    @Test func pagesWithAnotherQueryAreDifferent() {
        let index = URL(filePath: "/app/index.html")
        let general = [URLQueryItem(name: "tab", value: "general")]
        #expect(LocalPage(index: index, queryItems: general) == LocalPage(index: index, queryItems: general))
        #expect(LocalPage(index: index, queryItems: general).hashValue == LocalPage(index: index, queryItems: general)
            .hashValue)
        #expect(LocalPage(index: index, queryItems: general) != LocalPage(index: index))
        #expect(LiteralPage(html: "a", queryItems: general) != LiteralPage(html: "a"))
        #expect(LiteralPage(html: "a", queryItems: general) == LiteralPage(html: "a", queryItems: general))
    }

    @Test func theQueryOfARequestDoesNotChangeTheFileThatAnswersIt() async throws {
        let fixture = try Fixture()
        let html = try await respond(to: "/index.html?tab=general&debug", content: fixture.content)
        #expect(html.statusCode == 200)
        #expect(html.body == Data("<p>index</p>".utf8))
        let script = try await respond(to: "/assets/main.js?v=2", content: fixture.content)
        #expect(script.statusCode == 200)
        #expect(script.headers["Content-Type"] == "text/javascript; charset=utf-8")
        #expect(try await respond(to: "/nope?index.html", content: fixture.content).statusCode == 404)

        let literal = SchemeResponse.Content.page(LiteralPage(html: Data("<p>hi</p>".utf8)))
        #expect(try await respond(to: "/?theme=dark", content: literal).body == Data("<p>hi</p>".utf8))
        #expect(try await respond(to: "/other?theme=dark", content: literal).statusCode == 404)
    }

    @Test func pagesToPrintAreEqualWhenThePagesAre() {
        let document = PrintDocument.page(MemoryPage(responses: ["/": .notFound]))
        #expect(document == .page(MemoryPage(responses: ["/": .notFound])))
        #expect(document.hashValue == PrintDocument.page(MemoryPage(responses: ["/": .notFound])).hashValue)
        #expect(document != .page(MemoryPage(responses: [:])))
        #expect(document != .page(FailingPage()))
        #expect(document != .page(LiteralPage(html: Data())))
        #expect(PrintDocument.page(LiteralPage(html: Data("a".utf8))) == .page(LiteralPage(html: Data("a".utf8))))
        #expect(PrintDocument
            .page(LocalPage(index: URL(filePath: "/a"))) == .page(LocalPage(index: URL(filePath: "/a"))))
        #expect(PrintDocument
            .page(LocalPage(index: URL(filePath: "/a"))) != .page(ExternalPage(url: URL(filePath: "/a"))))
        #expect(PrintDocument.page(LocalPage(index: URL(filePath: "/a"))) != .pdfFile(URL(filePath: "/a")))
        #expect(Set([
            document,
            .page(LiteralPage(html: Data())),
            .page(LocalPage(index: URL(filePath: "/a"))),
            document,
        ]).count == 3)
    }

    // MARK: Ranges

    @Test(arguments: [
        (nil, nil),
        ("bytes=0-499", PageRange.between(0 ... 499)),
        ("bytes=500-", .from(500)),
        ("bytes=-200", .last(200)),
        ("bytes=-0", .last(0)),
        (" Bytes = 10 - 19 ", .between(10 ... 19)),
        ("bytes=0-99999999999999999999999", .between(0 ... .max)),
        ("bytes=99999999999999999999999-", .from(.max)),
        ("bytes=0-1,5-6", nil),
        ("bytes=5-3", nil),
        ("bytes=+1-2", nil),
        ("bytes=a-b", nil),
        ("items=0-1", nil),
        ("bytes=", nil),
        ("bytes=-", nil),
        ("bytes=0\u{301}-5", nil),
        ("bytes=0-5\u{301}", nil),
        ("bytes=-5\u{301}", nil),
        ("bytes=\u{661}-5", nil),
    ] as [(String?, PageRange?)])
    func rangeHeadersAreRead(header: String?, range: PageRange?) {
        #expect(PageRange(header: header) == range)
    }

    @Test(arguments: [
        (PageRange.from(500), 500 ..< 1000),
        (.from(999), 999 ..< 1000),
        (.from(1000), nil),
        (.from(-1), nil),
        (.between(0 ... 499), 0 ..< 500),
        (.between(900 ... 5000), 900 ..< 1000),
        (.between(0 ... .max), 0 ..< 1000),
        (.between(1000 ... 1001), nil),
        (.last(200), 800 ..< 1000),
        (.last(5000), 0 ..< 1000),
        (.last(0), nil),
    ] as [(PageRange, Range<Int>?)])
    func rangesSelectBytesOfTheContent(range: PageRange, bytes: Range<Int>?) {
        #expect(range.bytes(in: 1000) == bytes)
    }

    @Test func rangesSelectNothingInEmptyContent() {
        #expect(PageRange.from(0).bytes(in: 0) == nil)
        #expect(PageRange.last(1).bytes(in: 0) == nil)
        #expect(PageRange.between(0 ... 1).bytes(in: 0) == nil)
    }

    @Test func providersReceiveTheRangeAndAnswerIt() async throws {
        let data = Data((0 ..< 3000).map { UInt8($0 % 251) })
        let provider = RangePage(data: data, limit: 500)
        let content = SchemeResponse.Content.page(provider)

        let part = try await respond(to: "/sound.wav", range: "bytes=1000-1999", content: content)
        #expect(part.statusCode == 206)
        #expect(part.reason == "Partial Content")
        #expect(part.body == data.subdata(in: 1000 ..< 1500))
        #expect(part.headers["Content-Length"] == "500")
        #expect(part.headers["Content-Range"] == "bytes 1000-1499/3000")
        #expect(part.headers["Accept-Ranges"] == "bytes")
        #expect(part.headers["Content-Type"] == "audio/wav")

        let whole = try await respond(to: "/sound.wav", content: content)
        #expect(whole.statusCode == 200)
        #expect(whole.body == data)
        #expect(whole.headers["Content-Range"] == nil)

        let beyond = try await respond(to: "/sound.wav", range: "bytes=3000-", content: content)
        #expect(beyond.statusCode == 416)
        #expect(beyond.headers["Content-Range"] == "bytes */3000")
        #expect(beyond.body == Data("416 Range Not Satisfiable".utf8))

        _ = try await respond(to: "/sound.wav", range: "bytes=0-1,5-6", content: content)
        #expect(provider.log.ranges == [.between(1000 ... 1999), nil, .from(3000), nil])
    }

    @Test func partsOfUnknownLengthSayIt() async throws {
        let content = SchemeResponse.Content.page(MemoryPage(responses: [
            "/live": .part(Data("abc".utf8), at: 10, of: nil, mimeType: "audio/aac"),
        ]))
        let part = try await respond(to: "/live", range: "bytes=10-", content: content)
        #expect(part.headers["Content-Range"] == "bytes 10-12/*")
    }

    @Test func rangesOfFilesInDirectoriesArePartsOfThem() async throws {
        let fixture = try Fixture()
        let content = fixture.content
        let whole = try await respond(to: "/assets/main.js", content: content)
        #expect(whole.statusCode == 200)
        #expect(whole.headers["Content-Range"] == nil)

        let part = try await respond(to: "/assets/main.js", range: "bytes=4-6", content: content)
        #expect(part.statusCode == 206)
        #expect(part.body == Data("a =".utf8))
        #expect(part.headers["Content-Length"] == "3")
        #expect(part.headers["Content-Range"] == "bytes 4-6/9")
        #expect(part.headers["Accept-Ranges"] == "bytes")
        #expect(part.headers["Content-Type"] == "text/javascript; charset=utf-8")

        // Only a `GET` has a range, as HTTP says.
        let head = try await respond(to: "/assets/main.js", method: "HEAD", range: "bytes=-2", content: content)
        #expect(head.statusCode == 200)
        #expect(head.body.isEmpty)
        #expect(head.headers["Content-Range"] == nil)

        let beyond = try await respond(to: "/assets/main.js", range: "bytes=9-", content: content)
        #expect(beyond.statusCode == 416)
        #expect(beyond.headers["Content-Range"] == "bytes */9")

        let missing = try await respond(to: "/nope.js", range: "bytes=0-1", content: content)
        #expect(missing.statusCode == 404)
        #expect(missing.headers["Content-Range"] == nil)
    }

    @Test func partsOfFilesInDirectoriesHaveALimit() async throws {
        let fixture = try Fixture()
        let size = 3 * PageResponse.partLimit
        try Data(count: size).write(to: fixture.root.appending(path: "movie.mp4"))
        let part = try await respond(to: "/movie.mp4", range: "bytes=100-", content: fixture.content)
        #expect(part.statusCode == 206)
        #expect(part.body.count == PageResponse.partLimit)
        #expect(part.headers["Content-Range"] == "bytes 100-\(100 + PageResponse.partLimit - 1)/\(size)")
    }

    @Test func filesInDirectoriesStayOpenUntilAnotherIsAskedFor() async throws {
        let fixture = try Fixture()
        let provider = LocalPage(index: fixture.root.appending(path: "index.html"))
        let content = SchemeResponse.Content.page(provider)

        #expect(try await respond(to: "/assets/main.js", range: "bytes=0-2", content: content).body == Data("let".utf8))
        #expect(try await respond(to: "/assets/main.js", range: "bytes=4-6", content: content).body == Data("a =".utf8))
        #expect(try await respond(to: "/assets/main.js", content: content).body == Data("let a = 1".utf8))
        #expect(await provider.lastFile.openings == 1)

        #expect(try await respond(to: "/index.html", content: content).body == Data("<p>index</p>".utf8))
        #expect(try await respond(to: "/index.html", range: "bytes=3-7", content: content).body == Data("index".utf8))
        #expect(await provider.lastFile.openings == 2)

        #expect(try await respond(to: "/assets/main.js", range: "bytes=8-", content: content).body == Data("1".utf8))
        #expect(await provider.lastFile.openings == 3)
    }

    @Test func filesInDirectoriesThatChangeAreReadAsTheyAre() async throws {
        let fixture = try Fixture()
        let provider = LocalPage(index: fixture.root.appending(path: "index.html"))
        let content = SchemeResponse.Content.page(provider)
        let file = fixture.root.appending(path: "assets/main.js")
        #expect(try await respond(to: "/assets/main.js", content: content).body == Data("let a = 1".utf8))

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("0".utf8))
        try handle.close()
        let grown = try await respond(to: "/assets/main.js", range: "bytes=8-", content: content)
        #expect(grown.body == Data("10".utf8))
        #expect(grown.headers["Content-Range"] == "bytes 8-9/10")
        #expect(await provider.lastFile.openings == 1)
    }

    @Test func rangesOfLiteralPagesArePartsOfThem() async throws {
        let content = SchemeResponse.Content.page(LiteralPage(html: Data("<p>hi</p>".utf8)))
        let part = try await respond(to: "/", range: "bytes=0-2", content: content, contentSecurityPolicy: "x")
        #expect(part.statusCode == 206)
        #expect(part.body == Data("<p>".utf8))
        #expect(part.headers["Content-Range"] == "bytes 0-2/9")
        #expect(part.headers["Content-Security-Policy"] == "x")
        #expect(try await respond(to: "/", range: "bytes=9-", content: content).statusCode == 416)
    }

    @Test func headRequestsHaveNoRange() async throws {
        let provider = RangePage(data: Data(count: 100))
        _ = try await respond(to: "/sound.wav", method: "HEAD", range: "bytes=0-1", content: .page(provider))
        #expect(provider.log.ranges == [nil])
    }
}

/// Whether the tests can make symbolic links: Windows lets only an administrator, or Developer Mode, make them.
enum SymbolicLinks {
    /// Whether a link can be made, which a link in a temporary directory of its own tries once.
    static let canBeMade: Bool = {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SymbolicLinks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                atPath: directory.appending(path: "link").path,
                withDestinationPath: "target"
            )
            return true
        }
        catch {
            return false
        }
    }()
}
