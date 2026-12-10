@testable import SwiftDuet
import Foundation
import Testing

/// The parts of a URL as macOS 12 reads them, with `URLComponents` and `host`, are those that macOS 13's
/// `path(percentEncoded:)` and `host(percentEncoded:)` give, which the tests' macOS has.
struct URLComponentsTests {
    /// URLs of SwiftDuet's origin, of web sites, of callbacks without a host, and of files.
    static let urls = [
        "be://be.localhost/assets/main.js?v=2",
        "be://be.localhost/a%2Fb/c%20d/",
        "be://be.localhost",
        "https://example.com",
        "https://Example.com:8443/",
        "https://example.com/path/with%3Fquestion?q=1#part",
        "http://127.0.0.1:49152/?code=4%2F0Ab&state=xyz",
        "http://[::1]:3000/callback",
        "com.example.app:/oauth?code=1",
        "file:///Users/me/My%20Folder/",
        "file:///tmp/index.html",
    ]

    @Test(arguments: urls) func `The paths and the host are macOS 13's`(text: String) throws {
        let url = try #require(URL(string: text))
        #expect(url.componentsPath(percentEncoded: true) == url.path(percentEncoded: true))
        #expect(url.componentsPath(percentEncoded: false) == url.path(percentEncoded: false))
        #expect(url.host == url.host(percentEncoded: false))
        #expect(url.encodedPath == url.path(percentEncoded: true))
        #expect(url.decodedPath == url.path(percentEncoded: false))
        #expect(url.decodedHost == url.host(percentEncoded: false))
    }

    @Test func `A file URL made from a path keeps its last slash`() {
        let folder = URL(fileURLWithPath: "/tmp/Some Folder", isDirectory: true)
        #expect(folder.componentsPath(percentEncoded: false) == "/tmp/Some Folder/")
        #expect(folder.componentsPath(percentEncoded: false) == folder.path(percentEncoded: false))
        let file = folder.appendingPathComponent("a b.txt", isDirectory: false)
        #expect(file.componentsPath(percentEncoded: true) == file.path(percentEncoded: true))
    }
}
