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

    private let site = NavigationPolicy.Rules(
        origin: Origin(URL(string: "https://example.com/login")!)!,
        allowsWebOrigins: true,
        callback: URL(string: "myapp://oauth/done")
    )

    private func decide(_ url: String, _ target: NavigationPolicy.Target, _ rules: NavigationPolicy.Rules)
    -> NavigationPolicy.Decision {
        NavigationPolicy.decide(URL(string: url)!, target: target, rules: rules)
    }

    @Test func webSitesGoAnywhereOnTheWeb() {
        #expect(decide("https://example.com/next", .mainFrame, site) == .allow)
        #expect(decide("https://id.example.org/authorize", .mainFrame, site) == .allow)
        #expect(decide("http://localhost:3000/", .mainFrame, site) == .allow)
        #expect(decide("mailto:a@example.com", .mainFrame, site) == .openExternally)
        #expect(decide("https://id.example.org/", .newWindow, site) == .openExternally)
        #expect(decide("zoommtg://join", .mainFrame, site) != .allow)
        #expect(decide("file:///etc/passwd", .mainFrame, site) != .allow)
    }

    @Test func navigationsThatReachTheCallbackAreIntercepted() {
        #expect(decide("myapp://oauth/done?code=1#state=2", .mainFrame, site) == .intercept)
        #expect(decide("MYAPP://OAUTH/done/more", .mainFrame, site) == .intercept)
        #expect(decide("myapp://oauth/done", .newWindow, site) == .intercept)
        #expect(decide("myapp://oauth/done", .subframe, site) == .allow)
        #expect(decide("myapp://oauth/donex", .mainFrame, site) != .intercept)
        #expect(decide("myapp://other/done", .mainFrame, site) != .intercept)
    }

    @Test func callbacksMatchTheirSchemeOriginAndPath() {
        func reaches(_ url: String, _ callback: String) -> Bool {
            NavigationPolicy.reaches(URL(string: url)!, callback: URL(string: callback)!)
        }
        #expect(reaches("http://127.0.0.1:8765/callback?code=1", "http://127.0.0.1:8765/callback"))
        #expect(!reaches("http://127.0.0.1:8766/callback", "http://127.0.0.1:8765/callback"))
        #expect(!reaches("https://127.0.0.1:8765/callback", "http://127.0.0.1:8765/callback"))
        #expect(reaches("https://example.com:443/cb/", "https://example.com/cb"))
        #expect(reaches("https://example.com/anything", "https://example.com/"))
        #expect(reaches("com.example.app:/oauth2redirect?code=1", "com.example.app:/oauth2redirect"))
        #expect(!reaches("com.example.app:/other", "com.example.app:/oauth2redirect"))
        #expect(!reaches("com.example.app://host/oauth2redirect", "com.example.app:/oauth2redirect"))
    }

    @Test func pagesOfSwiftDuetHaveNoCallback() {
        #expect(decide("myapp://oauth/done", .mainFrame, app) != .intercept)
    }
}
