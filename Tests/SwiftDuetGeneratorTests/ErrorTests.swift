@testable import SwiftDuetGenerator
import Foundation
import Testing

/// What the generator refuses, and how it says so.
struct ErrorTests {
    /// The errors for a window `W` whose body is `members`, after `types`, with no file generated.
    private func errors(members: String, types: String = "") throws -> [String] {
        let sandbox = try Sandbox()
        try sandbox.write("W.swift", types + "\n@Exposed(\"W.ts\") final class W: Window {\n" + members + "\n}")
        let result = sandbox.generate()
        #expect(result.files.isEmpty)
        return result.diagnostics.map(\.message)
    }

    @Test(arguments: [
        ("@Tell var a: Missing? = nil", "", "can't find the type 'Missing' in the files read"),
        ("@Tell var a = make()", "", "sd-cli generate can't infer the type of the @Tell property 'a'"),
        (
            "@Tell var a = Mode.on",
            "enum Mode: String, Codable { case on }",
            "can't infer the type of the @Tell property"
        ),
        (
            "@Tell var a: Mode = .on",
            "enum Mode: Codable { case on }",
            "the enum 'Mode' needs a String or integer raw value"
        ),
        (
            "@Tell var a: Shape? = nil",
            "enum Shape: Codable { case dot, line(Int)\nfunc encode(to encoder: Encoder) throws {} }",
            "'Shape' has its own encode(to:)"
        ),
        (
            "@Tell var a: Shape? = nil",
            "enum Shape: Codable { case dot, line((Int, Int)) }",
            "the type '(Int, Int)' can't be used from JavaScript"
        ),
        (
            "@Tell var a: Item? = nil",
            "struct Item: Codable { var x: Int\nfunc encode(to encoder: Encoder) throws {} }",
            "'Item' has its own encode(to:)"
        ),
        (
            "@Tell var a: Item? = nil",
            "struct Item: Codable { var x: Int }\nextension Item { init(from decoder: Decoder) throws { x = 0 } }",
            "'Item' has its own init(from:)"
        ),
        ("@Tell var a: [Double: Int] = [:]", "", "dictionaries used from JavaScript need String or Int keys"),
        ("@Tell var a: [Int64: Int] = [:]", "", "JSONEncoder encodes 'Int64' keys as an array"),
        ("@Tell var a: Dictionary<UInt8, Int> = [:]", "", "JSONEncoder encodes 'UInt8' keys as an array"),
        ("@Tell var a: Named? = nil", "protocol Named {}", "'Named' is a protocol"),
        ("@Tell var a: (Int, Int)? = nil", "", "the type '(Int, Int)' can't be used from JavaScript"),
        ("@Tell var a: Any? = nil", "", "the type 'Any' can't be used from JavaScript"),
        ("@Invocable func f(x: @escaping () -> Void) {}", "", "can't be used from JavaScript"),
        ("@Tell var a: Item? = nil", "struct Item: Codable { lazy var x = 0 }", "'lazy' properties"),
        ("@Tell var a: Box? = nil", "struct Box<T: Codable>: Codable { var t: T }", "'Box' needs 1 generic arguments"),
        ("@Tell var a: Pair? = nil", "typealias Pair<T> = [T]", "doesn't support generic type aliases"),
        ("@Tell var a: Loop? = nil", "typealias Loop = Loop", "the type alias 'Loop' refers to itself"),
        ("@Tell var a: Promise? = nil", "struct Promise: Codable {}", "would hide the generated code's 'Promise'"),
        ("@Tell var a: WState? = nil", "struct WState: Codable {}", "the generated 'WState' of 'W' has the same name"),
        ("@Tell let a = 0", "", "@Tell can only be applied to a 'var' property"),
        ("@Ask func f() -> Bool", "", "@Ask methods must be 'async throws(AskError)'"),
        (
            "@Tell var a = 0\n@Tell(\"a\") var b = 0",
            "",
            "another @Tell property of 'W' already has the JavaScript name 'a'"
        ),
    ])
    func refusedDeclarations(members: String, types: String, message: String) throws {
        let messages = try errors(members: members, types: types)
        #expect(messages.contains { $0.contains(message) }, "\(messages)")
    }

    @Test func errorsNameTheFileLineAndColumn() throws {
        let sandbox = try Sandbox()
        try sandbox.write(
            "Sources/W.swift",
            "@Exposed(\"W.ts\") final class W: Window {\n    @Tell var a: Missing? = nil\n}"
        )
        let result = sandbox.generate()
        #expect(result.diagnostics.map(\.description) == [
            sandbox.url("Sources/W.swift").path + ":2:18: error: can't find the type 'Missing' in the files read; "
                + "add the file or directory that declares it",
        ])
    }

    @Test func errorsPointAtSuperclassesParametersAndResults() throws {
        let sandbox = try Sandbox()
        try sandbox.write("Base.swift", "@Exposed class Base: Elsewhere {}")
        try sandbox.write(
            "W.swift",
            """
            @Exposed("W.ts") final class W: Base {
                @Invocable func put(value: Missing) {}
                @Invocable func get() -> (Int, Int) { (0, 0) }
                @Ask func pick() async throws(AskError) -> [Double: Int]
            }
            """
        )
        let base = sandbox.url("Base.swift").path
        let window = sandbox.url("W.swift").path
        #expect(sandbox.generate().diagnostics.map(\.description) == [
            base + ":1:22: error: the superclass 'Elsewhere' of 'W' isn't in the files read; add the file or "
                + "directory that declares it",
            window + ":2:32: error: can't find the type 'Missing' in the files read; add the file or directory "
                + "that declares it",
            window + ":3:30: error: the type '(Int, Int)' can't be used from JavaScript; use a Codable structure, "
                + "an enum with a raw value or with associated values, or a standard type such as String, Int, Bool, "
                + "Date, an array or a dictionary",
            window + ":4:49: error: dictionaries used from JavaScript need String or Int keys; JSONEncoder "
                + "encodes 'Double' keys as an array",
        ])
    }

    @Test func ambiguousTypesAreErrors() throws {
        let sandbox = try Sandbox()
        try sandbox.write("A/Item.swift", "struct Item: Codable { var a: Int }")
        try sandbox.write("B/Item.swift", "struct Item: Codable { var b: Int }")
        try sandbox.write("W.swift", "@Exposed(\"W.ts\") final class W: Window { @Tell var item: Item? = nil }")
        let messages = sandbox.generate().diagnostics.map(\.message)
        #expect(messages == ["'Item' is ambiguous: it's declared in Item.swift and Item.swift"])
    }

    @Test func superclassesMustBeRead() throws {
        let sandbox = try Sandbox()
        try sandbox.write("W.swift", "@Exposed(\"W.ts\") final class W: Elsewhere {}")
        #expect(sandbox.generate().diagnostics.map(\.message) == [
            "the superclass 'Elsewhere' of 'W' isn't in the files read; add the file or directory that declares it",
        ])
    }

    @Test func namesRepeatedAcrossTheHierarchyAreErrors() throws {
        let sandbox = try Sandbox()
        try sandbox.write(
            "W.swift",
            """
            @Exposed class Base: Window { @Tell var title = "" }
            @Exposed("W.ts") final class W: Base { @Tell("title") var name = "" }
            """
        )
        #expect(sandbox.generate().diagnostics.map(\.message) == [
            "the JavaScript name 'title' of this @Tell property is already used by Base",
        ])
    }

    @Test func windowsInTheSameFileNeedDifferentNames() throws {
        let sandbox = try Sandbox()
        try sandbox.write("A/W.swift", "@Exposed(\"/W.ts\") final class W: Window {}")
        try sandbox.write("B/W.swift", "@Exposed(\"/W.ts\") final class W: Window {}")
        let messages = sandbox.generate().diagnostics.map(\.message)
        #expect(messages ==
            ["the generated 'W' of 'W' has the same name as the generated code of 'W' in the same file"])
    }

    @Test func pathsMustNameAFile() throws {
        let sandbox = try Sandbox()
        try sandbox.write("W.swift", "@Exposed(\"Web/\") final class W: Window {}")
        #expect(sandbox.generate().diagnostics.map(\.message) == [
            "the path of @Exposed must name a file, such as \"../Web/MainWindow.ts\"",
        ])
    }
}
