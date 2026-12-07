@testable import SwiftDuet
import Foundation
import Testing

struct JSONTests {
    struct Book: Encodable {
        var title: String
        var year: Int?
        var tags: [String]
    }

    private func encode(_ value: some Encodable) -> String? {
        JSON.encode(value, with: JSON.makeEncoder(), subject: "test value")
    }

    private func recording(_ body: () -> Void) -> [String] {
        let recorder = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(recorder, operation: body)
        return recorder.messages
    }

    @Test func encodesValues() {
        #expect(encode(42) == "42")
        #expect(encode(2.5) == "2.5")
        #expect(encode("a/b\"\n") == #""a/b\"\n""#)
        #expect(encode(Book(title: "T", year: nil, tags: ["x"])) == #"{"tags":["x"],"title":"T"}"#)
        #expect(encode(Int?.none) == "null")
    }

    @Test func encodesDatesWithMilliseconds() {
        let date = Date(timeIntervalSince1970: 1_795_428_000.25)
        #expect(encode(date) == #""2026-11-23T10:00:00.250Z""#)
    }

    @Test func parsesDatesWithAndWithoutFractions() throws {
        let decoder = JSON.makeDecoder()
        let dates = try decoder.decode(
            [Date].self,
            from: Data(#"["2026-11-23T10:00:00.250Z","2026-11-23T10:00:00Z"]"#.utf8)
        )
        #expect(dates.map(\.timeIntervalSince1970) == [1_795_428_000.25, 1_795_428_000])
        #expect(throws: DecodingError.self) {
            try decoder.decode(Date.self, from: Data(#""yesterday""#.utf8))
        }
    }

    @Test func nonFiniteNumbersAreNotSent() {
        let errors = recording {
            #expect(encode(Double.nan) == nil)
            #expect(encode([1.0, .infinity]) == nil)
        }
        #expect(errors.count == 2)
        #expect(errors.last?.contains("test value cannot be represented in JSON") == true)
    }
}
