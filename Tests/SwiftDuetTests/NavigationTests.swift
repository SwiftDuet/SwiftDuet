@testable import SwiftDuet
import Foundation
import Testing

struct NavigationTests {
    private let app = Origin.app
    private let devServer = Origin(URL(string: "http://localhost:5173/index.html")!)!

    private func decide(_ url: String, _ target: NavigationPolicy.Target, _ origin: Origin) -> NavigationPolicy
    .Decision {
        NavigationPolicy.decide(URL(string: url)!, target: target, appOrigin: origin)
    }

    @Test func originsAreNormalised() {
        #expect(Origin(URL(string: "HTTP://LocalHost:80/a")!) == Origin(scheme: "http", host: "localhost", port: nil))
        #expect(Origin(URL(string: "http://[::1]:5173/")!)?.host == "::1")
        #expect(Origin(URL(string: "mailto:a@example.com")!) == nil)
        #if os(Windows)
            #expect(Origin.app.url(path: "/index.html").absoluteString == "https://be.localhost/index.html")
        #else
            #expect(Origin.app.url(path: "/index.html").absoluteString == "be://be.localhost/index.html")
        #endif
    }

    @Test func theApplicationsOwnOriginIsAllowed() {
        #expect(decide("\(app)/other.html", .mainFrame, app) == .allow)
        #expect(decide("http://localhost:5173/page", .mainFrame, devServer) == .allow)
    }

    @Test func otherOriginsOpenInTheSystem() {
        #expect(decide("https://example.com", .mainFrame, app) == .openExternally)
        #expect(decide("mailto:a@example.com", .mainFrame, app) == .openExternally)
        #expect(decide("http://localhost:3000/", .mainFrame, devServer) == .openExternally)
        #expect(decide("https://example.com", .newWindow, app) == .openExternally)
    }

    @Test func otherSchemesAndNewWindowsAreIgnored() {
        #expect(decide("file:///etc/passwd", .mainFrame, app) != .allow)
        #expect(decide("file:///etc/passwd", .mainFrame, app) != .openExternally)
        #expect(decide("zoommtg://join", .newWindow, app) != .openExternally)
        #expect(decide("\(app)/x.html", .newWindow, app) != .allow)
        #expect(decide("\(app)/x.html", .newWindow, app) != .openExternally)
    }

    @Test func framesAreNotIntercepted() {
        #expect(decide("https://example.com/embed", .subframe, app) == .allow)
    }
}
