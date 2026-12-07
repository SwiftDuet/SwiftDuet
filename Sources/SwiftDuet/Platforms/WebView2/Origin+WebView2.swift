// MARK: - Origin + WebView2

extension Origin {
    /// The origin from which SwiftDuet serves `.local`, `.literal` and `.other` pages. WebView2 lets applications
    /// answer the requests to any URL, and `https` gives pages everything that the web keeps for secure origins.
    static let app = Origin(scheme: "https", host: "be.localhost", port: nil)
}
