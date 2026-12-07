// MARK: - Origin + WebKitGTK

extension Origin {
    /// The origin from which SwiftDuet serves `.local`, `.literal` and `.other` pages. WebKitGTK lets applications
    /// serve schemes of their own.
    static let app = Origin(scheme: "be", host: "be.localhost", port: nil)
}
