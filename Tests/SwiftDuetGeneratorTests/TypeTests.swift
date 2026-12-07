@testable import SwiftDuetGenerator
import Foundation
import Testing

/// How Swift types become the types of the generated code.
struct TypeTests {
    /// The TypeScript generated for `source`, a file with a window `W` that generates `W.ts`.
    private func typeScript(_ source: String) throws -> String {
        let sandbox = try Sandbox()
        try sandbox.write("W.swift", source)
        let result = sandbox.generate()
        #expect(result.diagnostics.isEmpty, "\(result.diagnostics)")
        return sandbox.contents(result.files, "W.ts") ?? ""
    }

    /// The TypeScript generated for a window `W` whose body is `members`, after `types`.
    private func typeScript(members: String, types: String = "") throws -> String {
        try typeScript(types + "\n@Exposed(\"W.ts\") final class W: Window {\n" + members + "\n}")
    }

    @Test(arguments: [
        ("@Tell var a = 0", "readonly a: number"),
        ("@Tell var a = -1.5", "readonly a: number"),
        ("@Tell var a = \"\"", "readonly a: string"),
        ("@Tell var a = true", "readonly a: boolean"),
        ("@Tell var a = [1, 2]", "readonly a: readonly number[]"),
        ("@Tell var a = [\"x\": true]", "readonly a: { readonly [key: string]: boolean }"),
        ("@Tell var a = [String]()", "readonly a: readonly string[]"),
        ("@Tell var a: Int?", "readonly a: number | null"),
        ("@Tell var a: [Int?] = []", "readonly a: readonly (number | null)[]"),
        ("@Tell var a: [[Int]] = []", "readonly a: readonly (readonly number[])[]"),
        ("@Tell var a: Set<String> = []", "readonly a: readonly string[]"),
        ("@Tell var a: [Int: String] = [:]", "readonly a: { readonly [key: string]: string }"),
        ("@Tell var a: Dictionary<String, Double> = [:]", "readonly a: { readonly [key: string]: number }"),
        ("@Tell var a: Optional<Bool> = nil", "readonly a: boolean | null"),
        ("@Tell var a = Date()", "readonly a: string"),
        ("@Tell var a: Foundation.URL? = nil", "readonly a: string | null"),
        ("@Tell var a: UUID? = nil", "readonly a: string | null"),
        ("@Tell var a: Swift.Int64 = 0", "readonly a: number"),
        ("@Tell var a: Decimal = 0", "readonly a: number"),
    ])
    func standardTypes(member: String, expected: String) throws {
        #expect(try typeScript(members: member).contains(expected))
    }

    @Test func enumsBecomeUnionsOfTheirRawValues() throws {
        let code = try typeScript(
            members: "@Tell var a: Mode = .fast\n@Tell var b: Level = .low",
            types: """
            enum Mode: String, Codable { case fast, slow = "SLOW" }
            enum Level: Int, Codable {
                case low = -1, mid
                case high = 0x10, top
            }
            """
        )
        #expect(code.contains(#"export type Mode = "fast" | "SLOW""#))
        #expect(code.contains("export type Level = -1 | 0 | 16 | 17"))
    }

    @Test func structuresBecomeInterfaces() throws {
        let code = try typeScript(
            members: "@Tell var a = Item(name: \"\")",
            types: """
            /// An item.
            struct Item: Codable, Equatable {
                /// The name.
                var name: String
                var note: String?
                let id = 0
                var x, y: Double
                var observed = 0 { didSet {} }
                var computed: Int { 0 }
                static var shared = 0
            }
            """
        )
        #expect(code.contains("""
        /** An item. */
        export interface Item {
          /** The name. */
          readonly name: string
          readonly note?: string
          readonly id: number
          readonly x: number
          readonly y: number
          readonly observed: number
        }
        """))
    }

    @Test func codingKeysChooseAndRenameTheProperties() throws {
        let code = try typeScript(
            members: "@Tell var a = Person(first: \"\")",
            types: """
            struct Person: Codable, Equatable {
                var first: String
                var cache = 0
            }
            extension Person {
                enum CodingKeys: String, CodingKey {
                    case first = "first-name"
                }
            }
            """
        )
        #expect(code.contains("""
        export interface Person {
          readonly "first-name": string
        }
        """))
    }

    @Test func nestedGenericAndAliasedTypes() throws {
        let code = try typeScript(
            members: """
            struct Row: Codable, Equatable { var cells: [Cell] }
            @Tell var page: Page<Row>? = nil
            @Tell var score: Score = 0
            """,
            types: """
            typealias Score = Double
            struct Page<Item: Codable & Equatable>: Codable, Equatable {
                var items: [Item]
            }
            enum Cell: String, Codable { case empty, full }
            extension Page { struct Cursor: Codable { var offset: Int } }
            """
        )
        #expect(code.contains("export interface Page<Item> {\n  readonly items: readonly Item[]\n}"))
        #expect(code.contains("export interface WRow {\n  readonly cells: readonly Cell[]\n}"))
        #expect(code.contains("readonly page: Page<WRow> | null"))
        #expect(code.contains("readonly score: number"))
        #expect(!code.contains("Cursor"))
    }

    @Test func recursiveTypesReferToThemselves() throws {
        let code = try typeScript(
            members: "@Tell var tree = Node(children: [])",
            types: "struct Node: Codable, Equatable { var children: [Node] }"
        )
        #expect(code.contains("export interface Node {\n  readonly children: readonly Node[]\n}"))
    }

    @Test func invocableParametersAndResults() throws {
        let code = try typeScript(members: """
        @Invocable func a(x: Int, y: String?, z: Bool) -> String? { nil }
        @Invocable func b(_ value: Int, in place: String?) {}
        @Invocable(arguments: .object) func c(x: Int?) {}
        @Invocable(arguments: .object) func d() {}
        """)
        #expect(code.contains("""
          a(x: number, y: string | null | undefined, z: boolean): Promise<string | null> {
            return be.invoke("a", { x, y, z }) as Promise<string | null>
          },
        """))
        #expect(code.contains("""
          b(value: number, in_?: string | null): Promise<void> {
            return be.invoke("b", { value, in: in_ }) as Promise<void>
          },
        """))
        #expect(code.contains("""
          c(args: { readonly x?: number | null } = {}): Promise<void> {
            return be.invoke("c", args) as Promise<void>
          },
        """))
        #expect(code.contains("""
          d(): Promise<void> {
            return be.invoke("d", {}) as Promise<void>
          },
        """))
    }

    @Test func questionHandlers() throws {
        let code = try typeScript(members: """
        @Ask func a(x: Int, y: String?) async throws(AskError) -> Bool
        @Ask func b(x: Int?, y: Int) async throws(AskError) -> [String]
        """)
        #expect(code.contains("readonly a: (x: number, y?: string) => boolean | Promise<boolean>"))
        #expect(code.contains(
            "readonly b: (x: number | undefined, y: number) => readonly string[] | Promise<readonly string[]>"
        ))
        #expect(code.contains(#"  a: ["x", "y"],"#))
        #expect(code.contains(#"  b: ["x", "y"],"#))
    }

    @Test func subclassesIncludeWhatTheyInherit() throws {
        let sandbox = try Sandbox()
        try sandbox.write(
            "Base.swift",
            """
            @Exposed class Base: Window {
                @Tell var title = ""
                @Invocable func close() {}
            }
            class Plain: Base {}
            """
        )
        try sandbox.write(
            "Child.swift",
            """
            @Exposed("Child.ts") final class Child: Plain {
                @Tell var count = 0
                @Ask func sure() async throws(AskError) -> Bool
            }
            """
        )
        let result = sandbox.generate()
        #expect(result.diagnostics.isEmpty)
        #expect(sandbox.paths(result.files) == ["Child.ts"])
        let code = sandbox.contents(result.files, "Child.ts") ?? ""
        #expect(code.contains("export interface ChildState {\n  readonly title: string\n  readonly count: number\n}"))
        #expect(code.contains("close(): Promise<void>"))
        #expect(code.contains("readonly sure: () => boolean | Promise<boolean>"))
    }

    @Test func windowsWithTheSameFileShareIt() throws {
        let sandbox = try Sandbox()
        try sandbox.write(
            "Windows.swift",
            """
            enum Mode: String, Codable { case on, off }
            @Exposed("/Web/All.ts") final class A: Window { @Tell var mode: Mode = .on }
            @Exposed("/Web/All.ts") final class B: Window { @Tell var mode: Mode = .off }
            """
        )
        let result = sandbox.generate()
        let code = sandbox.contents(result.files, "Web/All.ts") ?? ""
        #expect(sandbox.paths(result.files) == ["Web/All.ts"])
        #expect(code.components(separatedBy: "export type Mode").count == 2)
        #expect(code.contains("export const A = Object.freeze({"))
        #expect(code.contains("export const B = Object.freeze({"))
    }
}
