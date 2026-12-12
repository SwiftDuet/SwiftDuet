@testable import SwiftDuetGenerator
import Foundation
import Testing

/// Where the generated files go, and which Swift files are read.
struct PathTests {
    @Test func relativePathsStartAtTheSwiftFile() throws {
        let sandbox = try Sandbox()
        try sandbox.write("App/Sources/UI/Main.swift", #"@Exposed("../../Web/Main.ts") final class Main: Window {}"#)
        let result = sandbox.generate()
        #expect(result.diagnostics.isEmpty)
        #expect(sandbox.paths(result.files) == ["App/Web/Main.ts"])
    }

    @Test func pathsStartingWithASlashStartAtTheEmitRoot() throws {
        let sandbox = try Sandbox()
        try sandbox.write("Sources/Main.swift", #"@Exposed("/gen/Main.ts") final class Main: Window {}"#)
        #expect(sandbox.paths(sandbox.generate().files) == ["gen/Main.ts"])
        #expect(sandbox.paths(sandbox.generate(emitRoot: "Web").files) == ["Web/gen/Main.ts"])
        let absolute = sandbox.url("Other").path
        #expect(sandbox.paths(sandbox.generate(emitRoot: absolute).files) == ["Other/gen/Main.ts"])
    }

    @Test func theExtensionFollowsTheLanguage() throws {
        let sandbox = try Sandbox()
        try sandbox.write(
            "Main.swift",
            """
            @Exposed("A.ts") final class A: Window {}
            @Exposed("B") final class B: Window {}
            @Exposed("C.js") final class C: Window {}
            """
        )
        #expect(sandbox.paths(sandbox.generate().files) == ["A.ts", "B.ts", "C.ts"])
        #expect(sandbox.paths(sandbox.generate(language: .javaScript).files) == ["A.js", "B.js", "C.js"])
    }

    @Test(.enabled(if: SymbolicLinks.canBeMade, "Windows makes symbolic links only with Developer Mode"))
    func symbolicLinksUseTheRealFile() throws {
        let sandbox = try Sandbox()
        try sandbox.write(
            "Shared/Sources/Main.swift",
            """
            struct Item: Codable { var name: String }
            @Exposed("../Web/Main.ts") final class Main: Window { @Tell var item = Item(name: "") }
            """
        )
        try sandbox.write("App/Placeholder.txt", "")
        try sandbox.link("App/Sources", to: "../Shared/Sources")
        try sandbox.link("App/Again", to: "../Shared/Sources")
        let result = sandbox.generate(["App"])
        #expect(result.diagnostics.isEmpty)
        #expect(sandbox.paths(result.files) == ["Shared/Web/Main.ts"])
    }

    @Test(.enabled(if: SymbolicLinks.canBeMade, "Windows makes symbolic links only with Developer Mode"))
    func theCollectionKeepsTheLinksFollowed() throws {
        let sandbox = try Sandbox()
        try sandbox.write("Shared/Main.swift", "struct Main {}")
        try sandbox.write("Shared/Notes.txt", "")
        try sandbox.write("App/Plain.swift", "struct Plain {}")
        try sandbox.link("App/Linked", to: "../Shared")
        try sandbox.link("App/Alias.swift", to: "../Shared/Main.swift")
        try sandbox.link("App/Notes", to: "../Shared/Notes.txt")
        var diagnostics: [GeneratorDiagnostic] = []
        let collection = SourceCollector.collection(
            of: ["App"],
            currentDirectory: sandbox.root,
            diagnostics: &diagnostics
        )
        let root = Paths.text(of: sandbox.root)
        #expect(collection.symbolicLinks == [root + "/App/Alias.swift", root + "/App/Linked"])
    }

    @Test func directoriesSkipHiddenEntriesAndOtherFiles() throws {
        let sandbox = try Sandbox()
        try sandbox.write(".build/Hidden.swift", #"@Exposed("Hidden.ts") final class Hidden: Window {}"#)
        try sandbox.write("Sources/.Hidden.swift", #"@Exposed("Dot.ts") final class Dot: Window {}"#)
        try sandbox.write("Sources/Notes.txt", #"@Exposed("Text.ts") final class Text: Window {}"#)
        try sandbox.write("Sources/Main.swift", #"@Exposed("Main.ts") final class Main: Window {}"#)
        #expect(sandbox.paths(sandbox.generate().files) == ["Sources/Main.ts"])
        #expect(sandbox.paths(sandbox.generate(["Sources/Notes.txt"]).files) == ["Sources/Text.ts"])
    }

    @Test(.enabled(if: SymbolicLinks.canBeMade, "Windows makes symbolic links only with Developer Mode"))
    func cyclesOfLinksEndTheWalk() throws {
        let sandbox = try Sandbox()
        try sandbox.write("Sources/Main.swift", #"@Exposed("Main.ts") final class Main: Window {}"#)
        try sandbox.link("Sources/Loop", to: "..")
        let result = sandbox.generate(["Sources"])
        #expect(result.diagnostics.isEmpty)
        #expect(sandbox.paths(result.files) == ["Sources/Main.ts"])
    }

    @Test func pathsOfTheSystemHaveOneText() {
        #expect(Paths.text("Sources/Main.swift") == "Sources/Main.swift")
        #if os(Windows)
            #expect(Paths.text(#"Sources\Main.swift"#) == "Sources/Main.swift")
            #expect(Paths.text(#"C:\Users\a b"#) == "/C:/Users/a b")
            #expect(Paths.text("c:/Users") == "/C:/Users")
            #expect(Paths.text("/C:/Users") == "/C:/Users")
            #expect(Paths.text(#"C:\"#) == "/C:/")
            #expect(Paths.text(#"\\server\share\a"#) == #"/\\server/share/a"#)
            #expect(Paths.text(#"\Users"#) == "/Users")
            #expect(Paths.system("/C:/Users/a b") == "C:/Users/a b")
            #expect(Paths.system("/C:") == "C:/")
            #expect(Paths.system(#"/\\server/share/a"#) == #"\\server\share\a"#)

            let directory = URL(fileURLWithPath: #"C:\App\Sources"#)
            #expect(Paths.absolute(#"..\Web\.\Main.ts"#, from: directory) == "/C:/App/Web/Main.ts")
            #expect(Paths.absolute(#"D:\Other"#, from: directory) == "/D:/Other")
            #expect(Paths.absolute(#"\Other"#, from: directory) == "/C:/Other")
            // Nothing is above a drive.
            #expect(Paths.absolute(#"..\..\..\.."#, from: directory) == "/C:")
            #expect(Paths.absolute(#"D:\..\Other"#, from: directory) == "/D:/Other")
            #expect(Paths.relative(URL(fileURLWithPath: #"C:\App\Web\a.ts"#), from: directory) == "../Web/a.ts")
            #expect(Paths.relative(URL(fileURLWithPath: #"D:\a.ts"#), from: directory) == "D:/a.ts")
        #else
            #expect(Paths.text("/Users/a b") == "/Users/a b")
            #expect(Paths.system("/Users/a b") == "/Users/a b")
            #expect(Paths
                .absolute("../Web/./Main.ts", from: URL(fileURLWithPath: "/App/Sources")) == "/App/Web/Main.ts")
        #endif
    }

    @Test func missingInputsAreErrors() throws {
        let sandbox = try Sandbox()
        let result = sandbox.generate(["Missing"])
        #expect(result.diagnostics.map(\.description) == ["Missing: error: no such file or directory"])
    }

    @Test func writingLeavesUnchangedFilesAlone() throws {
        let sandbox = try Sandbox()
        try sandbox.write("Main.swift", #"@Exposed("Web/Main.ts") final class Main: Window { @Tell var a = 0 }"#)
        let files = sandbox.generate().files
        #expect(try Generator.write(files) == [sandbox.url("Web/Main.ts")])
        #expect(try Generator.write(files).isEmpty)

        try sandbox.write("Main.swift", #"@Exposed("Web/Main.ts") final class Main: Window { @Tell var b = 0 }"#)
        #expect(try Generator.write(sandbox.generate().files) == [sandbox.url("Web/Main.ts")])
        let written = try String(contentsOf: sandbox.url("Web/Main.ts"), encoding: .utf8)
        #expect(written.contains("readonly b: number"))
    }

    @Test func theHeaderNamesTheSwiftFile() throws {
        let sandbox = try Sandbox()
        try sandbox.write("Sources/Main.swift", #"@Exposed("../Web/Main.ts") final class Main: Window {}"#)
        let contents = sandbox.contents(sandbox.generate().files, "Web/Main.ts")
        let header = "// Generated by sd-cli generate from ../Sources/Main.swift. Do not edit.\n"
        #expect(contents?.hasPrefix(header) == true)
    }

    @Test func anOutputDirectoryKeepsOnlyTheFileNames() throws {
        let sandbox = try Sandbox()
        try sandbox.write(
            "Sources/Main.swift",
            """
            @Exposed("../Web/A.ts") final class A: Window {}
            @Exposed("/Deep/B") final class B: Window {}
            """
        )
        var generator = Generator(language: .javaScript, currentDirectory: sandbox.root)
        generator.outputDirectory = "Out"
        generator.expectedFileNames = ["A.js", "B.js"]
        let result = generator.generate(["Sources"])
        #expect(result.diagnostics.isEmpty)
        #expect(sandbox.paths(result.files) == ["Out/A.js", "Out/B.js"])
    }

    @Test func theExpectedFilesMustMatch() throws {
        let sandbox = try Sandbox()
        try sandbox.write("Main.swift", #"@Exposed("A.ts") final class A: Window {}"#)
        var generator = Generator(language: .javaScript, currentDirectory: sandbox.root)
        generator.outputDirectory = sandbox.url("Out").path
        generator.expectedFileNames = ["B.js"]
        let result = generator.generate(["."])
        #expect(result.files.isEmpty)
        #expect(result.diagnostics.map(\.message) == [
            "'A.js' was generated, but the build-tool plugin didn't find the @Exposed path that names it",
            "the build-tool plugin found an @Exposed path for 'B.js', but no file of that name was generated; "
                + "write the path as a plain string literal",
        ])
    }
}
