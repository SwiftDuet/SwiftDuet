@testable import SwiftDuet
import Foundation
import Testing

/// Reads the files and URLs that the command line gives the application.
struct CommandLineTests {
    private let home = URL(fileURLWithPath: "/home/user", isDirectory: true)

    @Test func pathsAreFilesFromTheCurrentDirectory() {
        let urls = LaunchArguments.urls(
            fromArguments: ["notes.txt", "../shared/plan.md", "/tmp/a b.txt", "report:v2.txt"],
            currentDirectory: home
        )
        let paths = urls.map { $0.path(percentEncoded: false) }
        #expect(paths == [
            "/home/user/notes.txt",
            "/home/shared/plan.md",
            "/tmp/a b.txt",
            "/home/user/report:v2.txt",
        ])
        #expect(urls.allSatisfy { $0.isFileURL })
    }

    @Test func argumentsWithASchemeAreURLs() {
        let urls = LaunchArguments.urls(
            fromArguments: ["https://example.com/a?b=c", "file:///tmp/x.txt"],
            currentDirectory: home
        )
        #expect(urls.map(\.absoluteString) == ["https://example.com/a?b=c", "file:///tmp/x.txt"])
    }

    @Test func optionsAreLeftOutUntilTwoDashes() {
        let urls = LaunchArguments.urls(
            fromArguments: ["--verbose", "-x", "", "a.txt", "--", "-b.txt"],
            currentDirectory: home
        )
        #expect(urls.map(\.lastPathComponent) == ["a.txt", "-b.txt"])
        #expect(LaunchArguments.urls(fromArguments: [], currentDirectory: home).isEmpty)
    }
}
