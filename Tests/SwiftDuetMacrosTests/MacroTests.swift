import SwiftDuetMacros
import SwiftParser
import SwiftSyntax
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import Testing

/// Expands the SwiftDuet macros in `source`, returning the code and the diagnostics' messages.
private func expand(_ source: String) -> (code: String, diagnostics: [String]) {
    let file = Parser.parse(source: source)
    let context = BasicMacroExpansionContext(
        sourceFiles: [file: .init(moduleName: "TestModule", fullFilePath: "test.swift")]
    )
    let macros: [String: MacroSpec] = [
        "Exposed": MacroSpec(type: ExposedMacro.self),
        "Tell": MacroSpec(type: TellMacro.self),
        "Invocable": MacroSpec(type: InvocableMacro.self),
        "Ask": MacroSpec(type: AskMacro.self),
    ]
    let expanded = file.expand(
        macroSpecs: macros,
        contextGenerator: { node in
            BasicMacroExpansionContext(sharingWith: context, lexicalContext: node.allMacroLexicalContexts())
        },
        indentationWidth: .spaces(4)
    )
    return (expanded.description, context.diagnostics.map(\.message))
}

/// The diagnostics for `members` written in the body of an `@Exposed` class.
private func diagnostics(inExposedClass members: String) -> [String] {
    expand("@Exposed final class W: Window {\n\(members)\n}").diagnostics
}

struct MacroTests {
    /// The test expansion drops the initial value from properties with accessors; the compiler keeps it and passes it
    /// to the `init` accessor.
    @Test func expandsAnExposedClass() {
        let result = expand(
            """
            @Exposed final class Clicker: Window {
                @Tell var count = 0
                @Tell("total", emit: .always) var sum: Double = 0
                @Invocable func click(direction: Direction) {}
                @Invocable("tap") func click(_ times: Int, in place: String) throws -> Int { 0 }
            }
            """
        )
        #expect(result.diagnostics.isEmpty)
        #expect(result.code == """
        final class Clicker: Window {
            var count {
                @storageRestrictions(initializes: _count)
                init(initialValue) {
                    _count = initialValue
                }
                get {
                    _count
                }
                set {
                    let changed = SwiftDuet.__swiftDuetHasChanged(_count, newValue)
                    _count = newValue
                    if changed {
                        self.__swiftDuetTell("count", property: "count", newValue)
                    }
                }
            }
        
            private var _count = 0
            var sum: Double {
                @storageRestrictions(initializes: _sum)
                init(initialValue) {
                    _sum = initialValue
                }
                get {
                    _sum
                }
                set {
                    _sum = newValue
                    self.__swiftDuetTell("total", property: "sum", newValue)
                }
            }
        
            private var _sum: Double = 0
            func click(direction: Direction) {}
            func click(_ times: Int, in place: String) throws -> Int { 0 }
        
            private enum __SwiftDuetArguments {
                nonisolated struct A0: Decodable {
                    let `direction`: Direction
                }
                nonisolated struct A1: Decodable {
                    let `times`: Int
                    let `in`: String
                }
            }
        
            override class func __swiftDuetRegister(_ registry: inout SwiftDuet.__SwiftDuetRegistry) {
                super.__swiftDuetRegister(&registry)
                registry.tell("count", property: "count", of: Clicker.self) {
                    $0.count
                }
                registry.tell("total", property: "sum", of: Clicker.self) {
                    $0.sum
                }
                registry.invocable("click", method: "click(direction:)", of: Clicker.self, keys: ["direction"], arguments: __SwiftDuetArguments.A0.self) { (target: Clicker, arguments: __SwiftDuetArguments.A0) throws -> any Encodable in
                    target.click(direction: arguments.`direction`)
                    return SwiftDuet.__SwiftDuetNull()
                }
                registry.invocable("tap", method: "click(_:in:)", of: Clicker.self, keys: ["times", "in"], arguments: __SwiftDuetArguments.A1.self) { (target: Clicker, arguments: __SwiftDuetArguments.A1) throws -> any Encodable in
                    return try target.click(arguments.`times`, in: arguments.`in`)
                }
            }
        }
        """)
    }

    @Test func publicClassesGetAPublicOverride() {
        let code = expand("@Exposed public final class W: Window {}").code
        #expect(code.contains("public override class func __swiftDuetRegister"))
        #expect(expand("@Exposed open class W: Window {}").code.contains("open override class func"))
    }

    @Test(arguments: [
        ("@Tell let a = 0", "@Tell can only be applied to a 'var' property"),
        ("@Tell static var a = 0", "@Tell cannot be applied to a 'static' property"),
        ("@Tell var a: Int { 0 }", "@Tell cannot be applied to a property with accessors or observers"),
        ("@Tell(\"a-b\") var a = 0", "'a-b' is not a valid JavaScript identifier"),
        ("@Tell(\"\\(x)\") var a = 0", "the JavaScript name must be a string literal"),
        (
            "@Tell var `default` = 0",
            "'default' is a reserved word in JavaScript; give it another name with @Tell(\"name\")"
        ),
        ("@Tell(emit: .sometimes) var a = 0", "'emit:' must be '.onChange' or '.always'"),
        (
            "@Tell var a = 0\n@Tell(\"a\") var b = 0",
            "another @Tell property of 'W' already has the JavaScript name 'a'"
        ),
    ])
    func tellErrors(members: String, message: String) {
        #expect(diagnostics(inExposedClass: members) == [message])
    }

    @Test(arguments: [
        (
            "@Invocable func f() async {}",
            "@Invocable methods must be synchronous; change the state and start a 'Task' for asynchronous work"
        ),
        ("@Invocable static func f() {}", "@Invocable cannot be applied to a static method"),
        ("@Invocable func f<T: Decodable>(x: T) {}", "@Invocable cannot be applied to a generic method"),
        ("@Invocable func f(x: some Decodable) {}", "@Invocable cannot be applied to a generic method"),
        ("@Invocable func f(x: inout Int) {}", "@Invocable methods cannot have 'inout' parameters"),
        ("@Invocable func f(x: Int...) {}", "@Invocable methods cannot have variadic parameters"),
        ("@Invocable func f(x: Int = 1) {}", "@Invocable methods cannot have parameters with default values"),
        ("@Invocable func f(_ _: Int) {}", "@Invocable parameters must have a name"),
        ("@Invocable var x = 0", "@Invocable can only be applied to a method"),
        (
            "@Invocable func click(a: Int) {}\n@Invocable func click(b: Int) {}",
            "another @Invocable method of 'W' already has the JavaScript name 'click'; give one of them its own name with @Invocable(\"name\")"
        ),
    ])
    func invocableErrors(members: String, message: String) {
        #expect(diagnostics(inExposedClass: members) == [message])
    }

    @Test func membersNeedAnExposedClass() {
        let result = expand(
            """
            final class W: Window {
                @Tell var a = 0
                @Invocable func f() {}
            }
            """
        )
        #expect(result.diagnostics == [
            "@Tell can only be used in the body of an @Exposed class",
            "@Invocable can only be used in the body of an @Exposed class",
        ])
    }

    @Test func exposedNeedsASubclass() {
        #expect(expand("@Exposed struct S {}")
            .diagnostics == ["@Exposed can only be applied to a class that inherits from Window"])
        #expect(expand("@Exposed final class C {}").diagnostics == ["an @Exposed class must inherit from Window"])
    }

    @Test func exposedPathsDontChangeTheExpansion() {
        let source = "final class W: Window {\n    @Tell var a = 0\n}"
        let plain = expand("@Exposed " + source)
        let withPath = expand("@Exposed(\"../Web/W.ts\") " + source)
        #expect(withPath.diagnostics.isEmpty)
        #expect(withPath.code == plain.code)
    }

    @Test(arguments: [
        (#"@Exposed("\(name).ts") final class W: Window {}"#, "the path of @Exposed must be a string literal"),
        (
            #"@Exposed("") final class W: Window {}"#,
            "the path of @Exposed must name a file, such as \"../Web/MainWindow.ts\""
        ),
        (
            #"@Exposed("Web/") final class W: Window {}"#,
            "the path of @Exposed must name a file, such as \"../Web/MainWindow.ts\""
        ),
    ])
    func exposedPathErrors(source: String, message: String) {
        #expect(expand(source).diagnostics == [message])
    }

    @Test func invocableArgumentsStyle() {
        #expect(diagnostics(inExposedClass: "@Invocable(arguments: .object) func f(x: Int) {}").isEmpty)
        #expect(diagnostics(inExposedClass: "@Invocable(\"g\", arguments: .positional) func f(x: Int) {}").isEmpty)
        #expect(diagnostics(inExposedClass: "@Invocable(arguments: .named) func f(x: Int) {}") == [
            "'arguments:' must be '.positional' or '.object'",
        ])
    }

    @Test func expandsAnAskMethod() {
        let result = expand(
            """
            @Exposed final class W: Window {
                @Ask("pick", timeout: nil) func choose(_ options: [String], in place: String?) async throws(AskError) -> String?
                @Ask func canClose() async throws(AskError) -> Bool
            }
            """
        )
        #expect(result.diagnostics.isEmpty)
        #expect(result.code.contains("""
            func choose(_ options: [String], in place: String?) async throws(AskError) -> String? {
                nonisolated struct __SwiftDuetArguments: Encodable {
                    let `options`: [String]
                    let `in`: String?
                }
                return try await self.__swiftDuetAsk("pick", __SwiftDuetArguments(options: options, in: place), timeout: nil)
            }
        """))
        #expect(result.code.contains("""
                return try await self.__swiftDuetAsk("canClose", __SwiftDuetArguments(), timeout: .seconds(10))
        """))
        #expect(result.code.contains(#"registry.question("pick", method: "choose(_:in:)", of: W.self)"#))
        #expect(result.code.contains(#"registry.question("canClose", method: "canClose()", of: W.self)"#))
    }

    @Test(arguments: [
        ("@Ask func f() async throws(AskError) -> Bool { true }", "@Ask methods have no body; the macro writes it"),
        ("@Ask func f() throws(AskError) -> Bool", "@Ask methods must be 'async throws(AskError)'"),
        ("@Ask func f() async throws -> Bool", "@Ask methods must be 'async throws(AskError)'"),
        ("@Ask func f() async throws(AskError)", "@Ask methods must return the type of the answer"),
        ("@Ask static func f() async throws(AskError) -> Bool", "@Ask cannot be applied to a static method"),
        ("@Ask func f<T: Decodable>() async throws(AskError) -> T", "@Ask cannot be applied to a generic method"),
        (
            "@Ask func f(x: Int = 0) async throws(AskError) -> Bool",
            "@Ask methods cannot have parameters with default values"
        ),
        ("@Ask func f(_ _: Int) async throws(AskError) -> Bool", "@Ask parameters must have a name"),
        ("@Ask(\"a-b\") func f() async throws(AskError) -> Bool", "'a-b' is not a valid JavaScript identifier"),
        (
            "@Ask(arguments: .named) func f() async throws(AskError) -> Bool",
            "'arguments:' must be '.positional' or '.object'"
        ),
        (
            "@Ask func f() async throws(AskError) -> Bool\n@Ask(\"f\") func g() async throws(AskError) -> Bool",
            "another @Ask method of 'W' already has the JavaScript name 'f'; give one of them its own name with @Ask(\"name\")"
        ),
    ])
    func askErrors(members: String, message: String) {
        #expect(diagnostics(inExposedClass: members) == [message])
    }

    @Test func askNeedsAnExposedClass() {
        let result = expand("final class W: Window {\n    @Ask func f() async throws(AskError) -> Bool\n}")
        #expect(result.diagnostics == ["@Ask can only be used in the body of an @Exposed class"])
    }
}
