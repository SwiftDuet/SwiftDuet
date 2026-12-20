@testable import SwiftDuet
import Foundation
import Testing

/// A request that records how it ended.
@MainActor
private final class RecordedRequest: AnswerableRequest {
    nonisolated let url: URL?
    nonisolated let method: String? = "GET"
    nonisolated let range: String? = nil
    private(set) var statuses: [Int] = []
    private(set) var abandonments = 0

    init(_ path: String?) {
        url = path.flatMap { URL(string: "\(Origin.app)" + $0) }
    }

    func answer(with response: SchemeResponse) {
        statuses.append(response.statusCode)
    }

    func abandon() {
        abandonments += 1
    }
}

/// Answers `/now` at once, and anything else only after a minute, unless it's cancelled.
private struct PatientPage: Page {
    func response(to request: PageRequest) async throws -> PageResponse {
        if request.path != "/now" {
            try await Task.sleep(for: .seconds(60))
        }
        return PageResponse(Data("ok".utf8), mimeType: "text/plain")
    }
}

/// How Windows and Linux answer a page's requests to SwiftDuet's origin.
@MainActor
struct PageRequestsTests {
    private let requests = PageRequests()

    /// Hands `request` over, with `content` to answer it from.
    private func answer(_ request: RecordedRequest, content: SchemeResponse.Content) {
        requests.answer(request, content: content, contentSecurityPolicy: nil, windowName: "PageRequestsTests")
    }

    /// Waits until `request` is answered, for at most 5 seconds.
    private func waitForAnswer(to request: RecordedRequest) async throws {
        for _ in 0 ..< 500 where request.statuses.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func whatNeedsNoProviderIsAnsweredAtOnce() {
        let missing = RecordedRequest("/index.html")
        answer(missing, content: .none)
        #expect(missing.statuses == [404])

        // A request whose URL can't be read is never the page's.
        let unreadable = RecordedRequest(nil)
        answer(unreadable, content: .page(PatientPage()))
        #expect(unreadable.statuses == [404])
    }

    @Test func providersAnswerOnce() async throws {
        let request = RecordedRequest("/now")
        answer(request, content: .page(PatientPage()))
        #expect(request.statuses.isEmpty)
        try await waitForAnswer(to: request)
        #expect(request.statuses == [200])

        // It no longer waits, so there is nothing to abandon.
        requests.cancelAll()
        #expect(request.statuses == [200])
        #expect(request.abandonments == 0)
    }

    @Test func cancellingAbandonsOnlyTheRequestsThatWait() async throws {
        let waiting = [RecordedRequest("/a"), RecordedRequest("/b")]
        for request in waiting {
            answer(request, content: .page(PatientPage()))
        }
        requests.cancelAll()
        #expect(waiting.map(\.abandonments) == [1, 1])

        // Those that come afterwards, as the next page's, are answered, and the cancelled ones never are.
        let next = RecordedRequest("/now")
        answer(next, content: .page(PatientPage()))
        try await waitForAnswer(to: next)
        #expect(next.statuses == [200])
        #expect(waiting.map(\.statuses) == [[], []])
        requests.cancelAll()
        #expect(waiting.map(\.abandonments) == [1, 1])
    }
}
