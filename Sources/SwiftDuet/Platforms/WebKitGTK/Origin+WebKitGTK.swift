// MARK: - Origin + WebKitGTK

extension Origin {
    /// The origin from which SwiftDuet serves local, literal, and custom-provider pages (WebKitGTK supports registering
    /// custom URL schemes).
    static let app = Origin(scheme: "be", host: "be.localhost", port: nil)
}
