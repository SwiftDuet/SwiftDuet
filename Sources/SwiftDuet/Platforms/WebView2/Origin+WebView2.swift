// MARK: - Origin + WebView2

extension Origin {
    /// The origin from which SwiftDuet serves local, literal, and custom-provider pages. WebView2 lets applications
    /// intercept requests for any URL, and using `https` grants pages secure-context web APIs.
    static let app = Origin(scheme: "https", host: "be.localhost", port: nil)
}
