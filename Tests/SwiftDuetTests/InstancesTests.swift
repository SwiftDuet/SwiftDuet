@testable import SwiftDuet
import Foundation
import Testing

/// The rules that the application's instances and URL schemes follow on every platform.
struct InstancesTests {
    @Test(arguments: ["org.example.App", "com.example.my-app", "io.x_y.Z9", "a.b"])
    func `An identifier in reverse DNS is valid`(identifier: String) {
        #expect(ApplicationIdentifier.isValid(identifier))
    }

    @Test(arguments: ["", "App", "org..app", ".org.app", "org.app.", "org.9app", "org.my app", "org.café", "org.a/b"])
    func `Any other identifier isn't`(identifier: String) {
        #expect(!ApplicationIdentifier.isValid(identifier))
    }

    @Test func `An identifier has 255 characters at most`() {
        let identifier = "org." + String(repeating: "a", count: 251)
        #expect(ApplicationIdentifier.isValid(identifier))
        #expect(!ApplicationIdentifier.isValid(identifier + "a"))
    }

    @Test(arguments: ["myapp", "MyApp", "my-app.beta+1", "x"])
    func `A scheme that RFC 3986 allows is valid`(scheme: String) {
        #expect(URLScheme.isValid(scheme))
    }

    @Test(arguments: ["", "1app", "-app", "my_app", "my app", "café", "my:app"])
    func `Any other scheme isn't`(scheme: String) {
        #expect(!URLScheme.isValid(scheme))
    }

    @Test func `A URL of the application's own scheme on the command line is a URL`() {
        let urls = LaunchArguments.urls(
            fromArguments: ["myapp://callback?code=1234&state=a%20b"],
            currentDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        )
        #expect(urls.map(\.absoluteString) == ["myapp://callback?code=1234&state=a%20b"])
    }

    @Test func `A message between instances keeps the files and URLs, in order`() throws {
        let urls = try [
            #require(URL(string: "myapp://callback?code=1234&state=a%20b")),
            URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("a b.txt"),
        ]
        let message = InstanceMessage.encode(urls)
        #expect(InstanceMessage.decode(message) == urls)
        #expect(InstanceMessage.decode(InstanceMessage.encode([])) == [])
    }

    @Test func `A message that isn't one is nil`() {
        #expect(InstanceMessage.decode("") == nil)
        #expect(InstanceMessage.decode(#"{"urls": []}"#) == nil)
    }
}
