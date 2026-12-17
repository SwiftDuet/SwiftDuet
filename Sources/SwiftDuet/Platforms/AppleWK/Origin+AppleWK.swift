// MARK: - Origin + AppleWK

extension Origin {
    /// Custom URL origin used to serve `.local`, `.literal`, and `.other` pages via WebKit's URL scheme handler.
    static let app = Origin(scheme: "be", host: "be.localhost", port: nil)
}
