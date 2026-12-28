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

    @Test func numbersThatJavaScriptHoldsAreSent() {
        let errors = recording {
            #expect(encode(9_007_199_254_740_991) == "9007199254740991")
            #expect(encode(Int64(-9_007_199_254_740_991)) == "-9007199254740991")
            #expect(encode("9007199254740993") == #""9007199254740993""#)
            #expect(encode([9_007_199_254_740_993: "a"]) == #"{"9007199254740993":"a"}"#)
            #expect(encode(9_007_199_254_740_994.0) != nil)
            #expect(encode([1e17, 1e300, -1e19]) != nil)
            #expect(encode(Decimal(string: "9007199254740993.25")) == "9007199254740993.25")
        }
        #expect(errors.isEmpty)
    }

    @Test(arguments: [
        (9_007_199_254_740_992, "9007199254740992"),
        (-9_007_199_254_740_993, "-9007199254740993"),
        (Int64.max, "9223372036854775807"),
        (UInt64.max, "18446744073709551615"),
        (["a": [1, 9_007_199_254_740_993]], "9007199254740993"),
        (Decimal(string: "12345678901234567890"), "12345678901234567890"),
    ] as [(any Encodable & Sendable, String)])
    func integersThatJavaScriptMayChangeAreNotSent(value: any Encodable & Sendable, integer: String) throws {
        let errors = recording {
            #expect(encode(value) == nil)
        }
        #expect(errors.count == 1)
        let error = try #require(errors.first)
        #expect(
            error.hasPrefix("test value may change in the page: \(integer) is too large for JavaScript"),
            "\(error)"
        )
        #expect(error.contains("use a String"))
    }

    @Test func theErrorShowsTheKeyOfTheInteger() {
        let sales = (1 ... 20).map { ["id": $0] } + [["id": 9_007_199_254_740_993], ["id": 22]]
        let errors = recording {
            #expect(encode(sales) == nil)
        }
        #expect(errors.first?.hasSuffix(#"{"id":20},{"id":9007199254740993"#) == true)
        #expect(errors.first?.contains(#"{"id":1},"#) == false)
    }
}

// MARK: - LargeInteger

struct LargeIntegerTests {
    @Test(arguments: [
        ("", []),
        ("null", []),
        ("9007199254740991", []),
        ("-9007199254740991", []),
        ("9007199254740992", ["9007199254740992"]),
        ("-9007199254740992", ["-9007199254740992"]),
        ("[1,18446744073709551615,-9223372036854775808]", ["18446744073709551615", "-9223372036854775808"]),
        (#"{"a":9007199254740993,"b":{"c":[9007199254740994]}}"#, ["9007199254740993", "9007199254740994"]),
        (#"{ "a" : 9007199254740993 , "b" : [ 9007199254740994 ] }"#, ["9007199254740993", "9007199254740994"]),
        ("[9007199254740993.5,9.007199254740994e+15,12345678901234567E3,0.12345678901234567890]", []),
        (#"{"9007199254740993":"9007199254740993"}"#, []),
        (#"["\"9007199254740993","\\",9007199254740994,"\\\"9007199254740995"]"#, ["9007199254740994"]),
        (#""9007199254740993"#, []),
    ])
    func onlyLargeIntegersOutsideStringsAreFound(json: String, integers: [String]) {
        // The indices of a slice don't start at zero.
        let data = Data("9007199254740993 \(json)".utf8).dropFirst(17)
        let found = LargeInteger.all(in: data)
        #expect(found.map(\.text) == integers)
        #expect(found.map { String(decoding: data[$0.range], as: UTF8.self) } == integers)
    }
}
