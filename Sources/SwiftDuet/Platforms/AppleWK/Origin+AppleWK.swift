// MARK: - Origin + AppleWK

extension Origin {
    /// The origin from which SwiftDuet serves `.local`, `.literal` and `.other` pages. WebKit lets applications serve
    /// schemes of their own.
    static let app = Origin(scheme: "be", host: "be.localhost", port: nil)
}
