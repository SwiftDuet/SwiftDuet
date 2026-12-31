@testable import SwiftDuet
import Foundation
import Testing

// MARK: - Windows used by the tests

enum Direction: String, Codable {
    case up
    case down
}

struct FileNotFound: LocalizedError {
    var errorDescription: String? {
        "the file was not found"
    }
}

struct Point3: Codable, Equatable {
    var x: Int
    var label: String?
}

@Exposed
final class CounterWindow: Window {
    @Tell var count = 0
    @Tell("total") var sum = 0.0
    @Tell(emit: .always) var tick = 0
    @Tell var notice: String?
    @Tell var point = Point3(x: 1, label: nil)

    override var page: any Page {
        LiteralPage(html: "")
    }

    @Invocable func click(direction: Direction) {
        count += direction == .up ? 1 : -1
    }

    @Invocable("tap") func click(times: Int) -> Int {
        count += times
        return count
    }

    @Invocable func open(path: String) throws -> String {
        throw FileNotFound()
    }

    @Invocable func echo(value: Int?) -> Int? {
        value
    }

    @Invocable func greet(_ name: String, in place: String) -> String {
        "\(name) in \(place)"
    }

    @Invocable func setPoint(_ point: Point3) {
        self.point = point
    }

    @Invocable func notANumber() -> Double {
        .nan
    }
}

@Exposed
class BaseWindow: Window {
    @Tell var base = 1

    override var page: any Page {
        LiteralPage(html: "")
    }

    @Invocable func ping() -> String {
        "pong"
    }
}

@Exposed
final class DerivedWindow: BaseWindow {
    @Tell var derived = 2

    @Invocable func pong() -> String {
        "ping"
    }
}

@Exposed
class ParentWithName: Window {
    @Tell("shared") var first = 1

    override var page: any Page {
        LiteralPage(html: "")
    }
}

@Exposed
final class ChildRepeatingName: ParentWithName {
    @Tell("shared") var second = 2
}

/// A window whose sales have identifiers of 64 bits, which JavaScript may change.
@Exposed
final class SalesWindow: Window {
    struct Sale: Codable, Equatable {
        var id: Int64
        var soda = "cola"
    }

    @Tell var last: Sale?
    /// The numbers that the page sent, as Swift received them.
    var received: (weight: Double, price: Decimal)?

    override var page: any Page {
        LiteralPage(html: "")
    }

    @Invocable func refund(id: Int64) {
        last = Sale(id: id)
    }

    @Invocable func restore(_ sales: [Sale]) {
        last = sales.last
    }

    @Invocable func weigh(_ weight: Double, price: Decimal, id: UInt64?) {
        received = (weight, price)
    }

    @Invocable func largest() -> Int64 {
        .max
    }
}

// MARK: - Helpers

/// A bridge connected to a window, recording what it sends to the page.
@MainActor
final class Connection<W: Window> {
    final class Outbox {
        var messages: [String] = []
    }

    let window: W
    let bridge: Bridge
    private let outbox: Outbox

    init(_ window: W) {
        let outbox = Outbox()
        self.window = window
        self.outbox = outbox
        bridge = Bridge(window: window) { outbox.messages.append($0) }
        window.bridge = bridge
    }

    var messages: [String] {
        outbox.messages
    }

    func receive(_ text: String) {
        bridge.receive(text)
    }

    func clear() {
        outbox.messages.removeAll()
    }
}

/// Runs `body` handling programming errors as in release builds, and returns the errors reported.
@MainActor
private func recordingProgrammingErrors(_ body: () -> Void) -> [String] {
    let recorder = ProgrammingErrorRecorder()
    ProgrammingErrors.$recorder.withValue(recorder) {
        body()
    }
    return recorder.messages
}

// MARK: - Tests

@MainActor
struct BridgeTests {
    @Test func helloSendsAllState() {
        let connection = Connection(CounterWindow())
        connection.receive(#"{"t":"hello"}"#)
        #expect(connection.messages == [
            #"{"t":"tell","values":{"count":0,"total":0,"tick":0,"notice":null,"point":{"x":1}}}"#,
        ])
    }

    @Test func noTellsBeforeHello() {
        let connection = Connection(CounterWindow())
        connection.window.count = 5
        #expect(connection.messages.isEmpty)
        connection.receive(#"{"t":"hello"}"#)
        #expect(connection.messages.first?.contains(#""count":5"#) == true)
    }

    @Test func onChangeSendsOnlyChanges() {
        let connection = Connection(CounterWindow())
        connection.receive(#"{"t":"hello"}"#)
        connection.clear()
        connection.window.count = 1
        connection.window.count = 1
        connection.window.sum = 2.5
        #expect(connection.messages == [
            #"{"t":"tell","values":{"count":1}}"#,
            #"{"t":"tell","values":{"total":2.5}}"#,
        ])
    }

    @Test func alwaysSendsEveryAssignment() {
        let connection = Connection(CounterWindow())
        connection.receive(#"{"t":"hello"}"#)
        connection.clear()
        connection.window.tick = 0
        connection.window.tick = 0
        #expect(connection.messages == [
            #"{"t":"tell","values":{"tick":0}}"#,
            #"{"t":"tell","values":{"tick":0}}"#,
        ])
    }

    @Test func invocationSendsStateBeforeTheReply() {
        let connection = Connection(CounterWindow())
        connection.receive(#"{"t":"hello"}"#)
        connection.clear()
        connection.receive(#"{"t":"invoke","id":1,"name":"click","args":{"direction":"up"}}"#)
        #expect(connection.messages == [
            #"{"t":"tell","values":{"count":1}}"#,
            #"{"id":1,"ok":null}"#,
        ])
        #expect(connection.window.count == 1)
    }

    @Test func renamedOverloadReturnsAValue() {
        let connection = Connection(CounterWindow())
        connection.receive(#"{"t":"invoke","id":2,"name":"tap","args":{"times":3}}"#)
        #expect(connection.messages == [#"{"id":2,"ok":3}"#])
    }

    @Test func thrownErrorsRejectThePromise() {
        let connection = Connection(CounterWindow())
        connection.receive(#"{"t":"invoke","id":3,"name":"open","args":{"path":"/a"}}"#)
        #expect(connection.messages == [
            #"{"id":3,"error":{"type":"FileNotFound","message":"the file was not found"}}"#,
        ])
    }

    @Test func optionalArgumentsAcceptNullOrAbsence() {
        let connection = Connection(CounterWindow())
        connection.receive(#"{"t":"invoke","id":4,"name":"echo","args":{"value":null}}"#)
        connection.receive(#"{"t":"invoke","id":5,"name":"echo","args":{}}"#)
        connection.receive(#"{"t":"invoke","id":6,"name":"echo","args":{"value":7}}"#)
        #expect(connection.messages == [#"{"id":4,"ok":null}"#, #"{"id":5,"ok":null}"#, #"{"id":6,"ok":7}"#])
    }

    @Test func argumentsAreNamedByLabelOrInternalName() {
        let connection = Connection(CounterWindow())
        connection.receive(#"{"t":"invoke","id":7,"name":"greet","args":{"name":"Ana","in":"Lisboa"}}"#)
        #expect(connection.messages == [#"{"id":7,"ok":"Ana in Lisboa"}"#])
    }

    @Test func structuresAreDecoded() {
        let connection = Connection(CounterWindow())
        connection.receive(#"{"t":"hello"}"#)
        connection.clear()
        connection.receive(#"{"t":"invoke","id":8,"name":"setPoint","args":{"point":{"x":4,"label":"a"}}}"#)
        #expect(connection.messages == [
            #"{"t":"tell","values":{"point":{"label":"a","x":4}}}"#,
            #"{"id":8,"ok":null}"#,
        ])
    }

    @Test func inheritedTablesChain() {
        let connection = Connection(DerivedWindow())
        connection.receive(#"{"t":"hello"}"#)
        connection.receive(#"{"t":"invoke","id":1,"name":"ping","args":{}}"#)
        connection.receive(#"{"t":"invoke","id":2,"name":"pong","args":{}}"#)
        #expect(connection.messages == [
            #"{"t":"tell","values":{"base":1,"derived":2}}"#,
            #"{"id":1,"ok":"pong"}"#,
            #"{"id":2,"ok":"ping"}"#,
        ])
    }

    @Test func repeatedNamesInAHierarchyAreReportedOnFirstUse() {
        let errors = recordingProgrammingErrors {
            _ = Exposure.of(ChildRepeatingName.self)
        }
        #expect(errors.count == 1)
        #expect(errors.first?.contains("'shared'") == true)
    }

    // MARK: Programming errors (handled as in release builds)

    @Test(arguments: [
        (#"{"t":"invoke","id":9,"name":"nope","args":{}}"#, "unknown method 'nope'"),
        (#"{"t":"invoke","id":9,"name":"click","args":{}}"#, "missing argument 'direction'"),
        (#"{"t":"invoke","id":9,"name":"click","args":{"direction":"left"}}"#, "argument 'direction'"),
        (#"{"t":"invoke","id":9,"name":"tap","args":{"times":true}}"#, "argument 'times': Expected to decode Int"),
        (#"{"t":"invoke","id":9,"name":"tap","args":{"times":1,"extra":2}}"#, "unexpected argument(s) 'extra'"),
        (#"{"t":"invoke","id":9,"name":"tap","args":{"times":true,"extra":2}}"#, "unexpected argument(s) 'extra'"),
        (#"{"t":"invoke","id":9,"name":"nope","args":3}"#, "'args': Expected to decode"),
        (
            #"{"t":"invoke","id":9,"name":"setPoint","args":{"point":{"x":"1"}}}"#,
            "argument 'point.x': Expected to decode Int"
        ),
        (#"{"t":"invoke","id":9,"name":"tap"}"#, "missing key 'args'"),
        (#"{"t":"invoke","id":9,"name":"tap","args":{"times":1},"x":1}"#, "Unexpected key 'x'"),
    ])
    func invalidInvocationsGetAProtocolError(message: String, problem: String) throws {
        let connection = Connection(CounterWindow())
        let errors = recordingProgrammingErrors {
            connection.receive(message)
        }
        #expect(errors.count == 1)
        let error = try #require(errors.first)
        #expect(error.contains(problem), "\(error)")
        #expect(error.contains("CounterWindow"))
        #expect(connection.messages.count == 1)
        #expect(connection.messages.first?.hasPrefix(#"{"id":9,"error":{"type":"ProtocolError","message":"#) == true)
    }

    @Test(arguments: [
        "not json",
        #"{"t":"bye"}"#,
        #"{"t":"invoke","name":"tap","args":{"times":1}}"#,
        #"{"t":"hello","id":"x"}"#,
        #"{"t":"drag"}"#,
        #"{"t":"drag","clicks":"1"}"#,
        #"{"t":"drag","clicks":1,"x":3}"#,
    ])
    func invalidMessagesWithoutAnIDAreDiscarded(message: String) {
        let connection = Connection(CounterWindow())
        let errors = recordingProgrammingErrors {
            connection.receive(message)
        }
        #expect(errors.count == 1)
        #expect(connection.messages.isEmpty)
    }

    @Test func dragMessagesAreAcceptedWithoutAReply() {
        let connection = Connection(CounterWindow())
        let errors = recordingProgrammingErrors {
            connection.receive(#"{"t":"drag","clicks":1}"#)
            connection.receive(#"{"t":"drag","clicks":2}"#)
        }
        #expect(errors.isEmpty)
        #expect(connection.messages.isEmpty)
    }

    @Test func messagesMustBeText() {
        let connection = Connection(CounterWindow())
        let errors = recordingProgrammingErrors {
            connection.bridge.receiveInvalidBody("{t = hello;}")
        }
        #expect(errors.first?.contains("JSON.stringify") == true)
        #expect(connection.messages.isEmpty)
    }

    @Test func unrepresentableReturnValuesGetAProtocolError() {
        let connection = Connection(CounterWindow())
        let errors = recordingProgrammingErrors {
            connection.receive(#"{"t":"invoke","id":1,"name":"notANumber","args":{}}"#)
        }
        #expect(errors.count == 1)
        #expect(connection.messages.first?.hasPrefix(#"{"id":1,"error":{"type":"ProtocolError""#) == true)
    }

    @Test func unrepresentableTellsAreNotSent() {
        let connection = Connection(CounterWindow())
        connection.receive(#"{"t":"hello"}"#)
        connection.clear()
        let errors = recordingProgrammingErrors {
            connection.window.sum = .infinity
        }
        #expect(errors.count == 1)
        #expect(errors.first?.contains("property 'sum' of CounterWindow") == true)
        #expect(connection.messages.isEmpty)
    }

    // MARK: Integers that JavaScript may change

    @Test func tellsWithALargeIntegerAreNotSent() {
        let connection = Connection(SalesWindow())
        connection.receive(#"{"t":"hello"}"#)
        connection.clear()
        let errors = recordingProgrammingErrors {
            connection.window.last = SalesWindow.Sale(id: 9_007_199_254_740_993)
        }
        #expect(errors.count == 1)
        #expect(errors.first?.hasPrefix(
            "property 'last' of SalesWindow may change in the page: 9007199254740993 is too large for JavaScript"
        ) == true)
        #expect(connection.messages.isEmpty)
    }

    @Test func returnValuesWithALargeIntegerGetAProtocolError() {
        let connection = Connection(SalesWindow())
        let errors = recordingProgrammingErrors {
            connection.receive(#"{"t":"invoke","id":1,"name":"largest","args":{}}"#)
        }
        #expect(errors.count == 1)
        #expect(errors.first?.hasPrefix("the value returned by method 'largest()' may change in the page") == true)
        #expect(connection.messages.first?.hasPrefix(#"{"id":1,"error":{"type":"ProtocolError""#) == true)
    }

    @Test(arguments: [
        (#"{"t":"invoke","id":1,"name":"refund","args":{"id":9007199254740992}}"#, "9007199254740992"),
        (#"{"t":"invoke","id":1,"name":"refund","args":{"id":-9007199254740992}}"#, "-9007199254740992"),
        (
            #"{"t":"invoke","id":1,"name":"restore","args":{"sales":[{"id":1,"soda":""},{"id":9007199254740994,"soda":""}]}}"#,
            "9007199254740994"
        ),
        (
            #"{"t":"invoke","id":1,"name":"weigh","args":{"weight":9007199254740992,"price":1,"id":9007199254740996}}"#,
            "9007199254740996"
        ),
        // `Int64.max`, as JavaScript writes it: it doesn't fit its type any more.
        (#"{"t":"invoke","id":1,"name":"refund","args":{"id":9223372036854776000}}"#, "9223372036854776000"),
    ])
    func argumentsWithALargeIntegerGetAProtocolError(message: String, integer: String) throws {
        let connection = Connection(SalesWindow())
        let errors = recordingProgrammingErrors {
            connection.receive(message)
        }
        #expect(errors.count == 1)
        let error = try #require(errors.first)
        #expect(error.contains(": \(integer) is too large for JavaScript"), "\(error)")
        #expect(error.contains("use a String instead. JSON received: {"))
        #expect(connection.window.last == nil)
        #expect(connection.window.received == nil)
        #expect(connection.messages.count == 1)
        #expect(connection.messages.first?.hasPrefix(#"{"id":1,"error":{"type":"ProtocolError","message":"#) == true)
    }

    @Test func largeNumbersReachArgumentsThatArentIntegers() throws {
        let connection = Connection(SalesWindow())
        let errors = recordingProgrammingErrors {
            connection.receive(
                #"{"t":"invoke","id":1,"name":"weigh","args":{"weight":100000000000000000000,"price":9007199254740993}}"#
            )
        }
        #expect(errors.isEmpty)
        let received = try #require(connection.window.received)
        #expect(received.weight == 1e20)
        #expect(received.price == Decimal(string: "9007199254740993"))
        #expect(connection.messages == [#"{"id":1,"ok":null}"#])
    }

    @Test func otherErrorsInAMessageWithALargeIntegerKeepTheirMessage() {
        let connection = Connection(SalesWindow())
        let errors = recordingProgrammingErrors {
            connection.receive(
                #"{"t":"invoke","id":1,"name":"weigh","args":{"weight":9007199254740992,"price":1,"id":"1"}}"#
            )
        }
        #expect(errors.count == 1)
        #expect(errors.first?.contains("argument 'id': Expected to decode") == true)
    }

    @Test func failedNavigationSendsStateAgain() {
        let connection = Connection(CounterWindow())
        connection.receive(#"{"t":"hello"}"#)
        connection.bridge.navigationStarted()
        connection.window.count = 3
        #expect(connection.messages.count == 1)
        connection.bridge.navigationFailed()
        #expect(connection.messages.last?.contains(#""count":3"#) == true)
    }
}

// MARK: - File drops

/// A window that records the files and images dropped on its page.
final class DropWindow: Window {
    var drops: [(urls: [URL], zone: String)] = []
    var images: [(data: Data, type: String, zone: String)] = []

    init(acceptsFileDrops: Bool = true) {
        super.init(configuration: .normal.acceptsFileDrops(acceptsFileDrops))
    }

    override var page: any Page {
        LiteralPage(html: "")
    }

    override func didDropFiles(_ urls: [URL], on zone: String) {
        drops.append((urls, zone))
    }

    override func didDropImage(_ data: Data, type: String, on zone: String) {
        images.append((data, type, zone))
    }
}

@MainActor
struct FileDropTests {
    let urls = [URL(fileURLWithPath: "/tmp/a.txt"), URL(fileURLWithPath: "/tmp/b")]
    let webp = Data("RIFF\0\0\0\0WEBPVP8 ".utf8)

    /// A connection to a ``DropWindow`` whose page has said `hello`, with nothing sent yet.
    func readyConnection(acceptsFileDrops: Bool = true) -> Connection<DropWindow> {
        let connection = Connection(DropWindow(acceptsFileDrops: acceptsFileDrops))
        connection.receive(#"{"t":"hello"}"#)
        connection.clear()
        return connection
    }

    @Test func dragsReachThePageOnlyAfterHello() {
        let connection = Connection(DropWindow())
        #expect(!connection.window.fileDragMoved(to: Point(x: 1, y: 2)))
        #expect(!connection.window.dropped(.files(urls), at: Point(x: 1, y: 2)))
        connection.receive(#"{"t":"hello"}"#)
        connection.clear()
        #expect(connection.window.fileDragMoved(to: Point(x: 12, y: 40.5)))
        #expect(connection.window.fileDragMoved(to: nil))
        #expect(connection.messages == [#"{"t":"fileDrag","x":12.0,"y":40.5}"#, #"{"t":"fileDrag"}"#])
    }

    @Test func droppedFilesReachTheZoneThatThePageNames() {
        let connection = readyConnection()
        let errors = recordingProgrammingErrors {
            #expect(connection.window.dropped(.files(urls), at: Point(x: 3, y: 4)))
            #expect(connection.messages == [#"{"t":"fileDrop","id":1,"x":3.0,"y":4.0}"#])
            connection.receive(#"{"t":"drop","id":1,"zone":"attachments"}"#)
        }
        #expect(errors.isEmpty)
        #expect(connection.window.drops.map(\.urls) == [urls])
        #expect(connection.window.drops.map(\.zone) == ["attachments"])
        #expect(connection.window.images.isEmpty)
        #expect(connection.messages.count == 1)
    }

    @Test func aDroppedImageReachesTheZoneThatThePageNames() {
        let connection = readyConnection()
        let errors = recordingProgrammingErrors {
            #expect(connection.window.dropped(.image(webp, type: "image/webp"), at: Point(x: 3, y: 4)))
            connection.receive(#"{"t":"drop","id":1,"zone":"photos"}"#)
        }
        #expect(errors.isEmpty)
        #expect(connection.window.images.map(\.data) == [webp])
        #expect(connection.window.images.map(\.type) == ["image/webp"])
        #expect(connection.window.images.map(\.zone) == ["photos"])
        #expect(connection.window.drops.isEmpty)
    }

    @Test func nothingIsDroppedWithoutContent() {
        let connection = readyConnection()
        #expect(!connection.window.dropped(.files([]), at: Point(x: 3, y: 4)))
        #expect(!connection.window.dropped(.image(Data(), type: "image/png"), at: Point(x: 3, y: 4)))
        #expect(connection.messages.isEmpty)
    }

    @Test func whatIsDroppedOutsideTheZonesIsIgnored() {
        let connection = readyConnection()
        let errors = recordingProgrammingErrors {
            connection.window.dropped(.files(urls), at: Point(x: 3, y: 4))
            connection.receive(#"{"t":"drop","id":1,"zone":null}"#)
            connection.window.dropped(.image(webp, type: "image/webp"), at: Point(x: 3, y: 4))
            connection.receive(#"{"t":"drop","id":2,"zone":null}"#)
        }
        #expect(errors.isEmpty)
        #expect(connection.window.drops.isEmpty)
        #expect(connection.window.images.isEmpty)
    }

    @Test func eachDropIsAnsweredOnce() {
        let connection = readyConnection()
        let errors = recordingProgrammingErrors {
            connection.window.dropped(.files(urls), at: Point(x: 3, y: 4))
            connection.receive(#"{"t":"drop","id":1,"zone":"a"}"#)
            connection.receive(#"{"t":"drop","id":1,"zone":"a"}"#)
            connection.receive(#"{"t":"drop","id":7,"zone":"a"}"#)
        }
        #expect(errors.count == 2)
        #expect(errors.first?.contains("wasn't asked for") == true)
        #expect(connection.window.drops.count == 1)
        #expect(connection.messages.count == 1)
    }

    @Test func filesCanComeWithTheMessage() {
        let connection = readyConnection()
        let errors = recordingProgrammingErrors {
            connection.bridge.receive(#"{"t":"drop","zone":"photos","batch":1,"files":2}"#, files: urls)
        }
        #expect(errors.isEmpty)
        #expect(connection.window.drops.map(\.urls) == [urls])
        #expect(connection.window.drops.map(\.zone) == ["photos"])
        #expect(connection.messages.isEmpty)
    }

    @Test func thePageGivesTheBytesOfAFileWithoutAPath() {
        let connection = readyConnection()
        let errors = recordingProgrammingErrors {
            connection.bridge.receive(#"{"t":"drop","zone":"photos","batch":3,"files":2}"#, files: [urls[0], nil])
            #expect(connection.messages == [#"{"t":"fileData","batch":3,"index":1}"#])
            let data = webp.base64EncodedString()
            connection.receive(#"{"t":"fileData","batch":3,"index":1,"type":"image/webp","data":"\#(data)"}"#)
        }
        #expect(errors.isEmpty)
        #expect(connection.window.drops.map(\.urls) == [[urls[0]]])
        #expect(connection.window.images.map(\.data) == [webp])
        #expect(connection.window.images.map(\.type) == ["image/webp"])
        #expect(connection.window.images.map(\.zone) == ["photos"])
    }

    @Test func withoutPathsEveryFileIsAskedFor() {
        let connection = readyConnection()
        connection.receive(#"{"t":"drop","zone":"photos","batch":1,"files":2}"#)
        #expect(connection.messages == [
            #"{"t":"fileData","batch":1,"index":0}"#,
            #"{"t":"fileData","batch":1,"index":1}"#,
        ])
        #expect(connection.window.drops.isEmpty)
    }

    @Test func fileDataThatIsntAnImageIsIgnored() {
        let connection = readyConnection()
        let errors = recordingProgrammingErrors {
            connection.receive(#"{"t":"drop","zone":"photos","batch":1,"files":2}"#)
            connection.receive(#"{"t":"fileData","batch":1,"index":0,"type":"text/plain","data":"aGk="}"#)
            connection.receive(#"{"t":"fileData","batch":1,"index":1,"type":null,"data":null}"#)
        }
        #expect(errors.isEmpty)
        #expect(connection.window.images.isEmpty)
    }

    @Test func fileDataThatWasntAskedForIsAProgrammingError() {
        let connection = readyConnection()
        let errors = recordingProgrammingErrors {
            connection.receive(#"{"t":"drop","zone":"photos","batch":1,"files":1}"#)
            connection.receive(#"{"t":"fileData","batch":1,"index":0,"type":null,"data":null}"#)
            connection.receive(#"{"t":"fileData","batch":1,"index":0,"type":null,"data":null}"#)
            connection.receive(#"{"t":"fileData","batch":2,"index":0,"type":null,"data":null}"#)
        }
        #expect(errors.count == 2)
        #expect(errors.first?.contains("weren't asked for") == true)
    }

    @Test func aWindowThatDoesntAcceptDropsRefusesThem() {
        let connection = readyConnection(acceptsFileDrops: false)
        #expect(!connection.window.fileDragMoved(to: Point(x: 1, y: 2)))
        #expect(!connection.window.dropped(.files(urls), at: Point(x: 1, y: 2)))
        let errors = recordingProgrammingErrors {
            connection.bridge.receive(#"{"t":"drop","zone":"photos","batch":1,"files":2}"#, files: urls)
        }
        #expect(errors.first?.contains("acceptsFileDrops(true)") == true)
        #expect(connection.window.drops.isEmpty)
        #expect(connection.messages.isEmpty)
    }

    @Test func aNavigationForgetsTheDrops() {
        let connection = readyConnection()
        connection.window.dropped(.files(urls), at: Point(x: 3, y: 4))
        connection.receive(#"{"t":"drop","zone":"photos","batch":1,"files":1}"#)
        connection.bridge.navigationStarted()
        connection.receive(#"{"t":"hello"}"#)
        let errors = recordingProgrammingErrors {
            connection.receive(#"{"t":"drop","id":1,"zone":"a"}"#)
            connection.receive(#"{"t":"fileData","batch":1,"index":0,"type":null,"data":null}"#)
        }
        #expect(errors.count == 2)
        #expect(connection.window.drops.isEmpty)
    }

    @Test(arguments: [
        #"{"t":"drop"}"#,
        #"{"t":"drop","zone":3,"batch":1,"files":1}"#,
        #"{"t":"drop","id":"1","zone":"a"}"#,
        #"{"t":"drop","id":1,"zone":"a","batch":1}"#,
        #"{"t":"drop","zone":"a","x":1}"#,
        #"{"t":"drop","zone":"a","batch":1}"#,
        #"{"t":"drop","zone":null,"batch":1,"files":1}"#,
        #"{"t":"fileData","batch":1,"index":0,"type":null}"#,
        #"{"t":"fileData","batch":1,"index":0,"type":"image/png","data":3}"#,
    ])
    func invalidDropMessagesAreDiscarded(message: String) {
        let connection = readyConnection()
        let errors = recordingProgrammingErrors {
            connection.bridge.receive(message, files: urls)
        }
        #expect(errors.count == 1)
        #expect(connection.window.drops.isEmpty)
        #expect(connection.messages.isEmpty)
    }
}

// MARK: - Image signatures

struct ImageSignatureTests {
    @Test(arguments: [
        ([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0], "image/png"),
        ([0xFF, 0xD8, 0xFF, 0xE0], "image/jpeg"),
        (Array("GIF89a".utf8), "image/gif"),
        (Array("GIF87a".utf8), "image/gif"),
        (Array("RIFF\0\0\0\0WEBP".utf8), "image/webp"),
        (Array("BM\0\0\0\0".utf8), "image/bmp"),
    ] as [([UInt8], String)])
    func recognizesImages(bytes: [UInt8], type: String) {
        #expect(ImageSignature.mimeType(of: Data(bytes)) == type)
    }

    @Test(arguments: [
        [UInt8](),
        Array("RIFF\0\0\0\0WAVE".utf8),
        Array("<html>".utf8),
        Array("BM".utf8),
        [0x89, 0x50, 0x4E],
    ])
    func refusesAnythingElse(bytes: [UInt8]) {
        #expect(ImageSignature.mimeType(of: Data(bytes)) == nil)
    }
}
