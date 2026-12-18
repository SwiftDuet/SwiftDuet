@testable import SwiftDuetBundler
import PathWorks
import Testing

struct PathsTests {
    @Test func `An absolute path is only tidied`() {
        #expect(Paths.absolute("/a/b/../c/./d", from: "/base") == "/a/c/d")
        #expect(Paths.absolute("/a/b/", from: "/base") == "/a/b")
        #expect(Paths.absolute("/../a", from: "/base") == "/a")
        #expect(Paths.absolute("/", from: "/base") == "/")
    }

    @Test func `A relative path is taken from the directory`() {
        #expect(Paths.absolute("Icon.png", from: "/Users/me/App") == "/Users/me/App/Icon.png")
        #expect(Paths.absolute("../Icons/./Icon.png", from: "/Users/me/App") == "/Users/me/Icons/Icon.png")
        #expect(Paths.absolute("../../../../Icon.png", from: "/Users/me/App") == "/Icon.png")
    }

    @Test func `A relative path without a directory is taken from the current one`() {
        #expect(Paths.absolute("Distribute.yaml") == Paths.currentDirectory.appendingPathComponent("Distribute.yaml"))
    }

    @Test func `The options keep absolute paths`() {
        let options = Bundler.Options(
            manifest: "/p/Sub/../Package.swift",
            configurations: ["/p/Distribute.yaml", "/p/Local/../Distribute2.yaml"],
            profile: nil,
            output: "/p/Out/"
        )
        #if os(Windows)
            // A path without a drive is on the current directory's.
            let drive = String(Paths.currentDirectory.prefix(2))
        #else
            let drive = ""
        #endif
        #expect(options.manifest == drive + "/p/Package.swift")
        #expect(options.configurations == [drive + "/p/Distribute.yaml", drive + "/p/Distribute2.yaml"])
        #expect(options.output == drive + "/p/Out")
    }

    #if os(Windows)
        @Test func `On Windows, an absolute path starts with its drive`() {
            #expect(Paths.absolute(#"D:\a\..\b"#, from: "C:/base") == "D:/b")
            #expect(Paths.absolute("/C:/a", from: "D:/base") == "C:/a")
            #expect(Paths.absolute("x", from: #"c:\base"#) == "C:/base/x")
            #expect(Paths.absolute("/a", from: "D:/base") == "D:/a")
            #expect(Paths.absolute("../../..", from: "C:/base") == "C:/")
            // As the PATH can have its directories, with a trailing \.
            #expect(Paths.absolute(#"C:\a\b\"#) == "C:/a/b")
            #expect(Paths.absolute(#"C:\a\b\"#).appendingPathComponent("x.exe") == "C:/a/b/x.exe")
        }

        @Test func `On Windows, an environment variable's name ignores case`() {
            #expect(Toolbox.environmentVariable("PATH", in: ["Path": #"C:\bin"#]) == #"C:\bin"#)
            #expect(Toolbox.environmentVariable("SystemRoot", in: ["SYSTEMROOT": #"C:\Windows"#]) == #"C:\Windows"#)
            #expect(Toolbox.environmentVariable("PATH", in: [:]) == nil)
        }
    #endif
}
