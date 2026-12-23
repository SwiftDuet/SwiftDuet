@testable import SwiftDuet
import Testing

/// The application's document types, and the identifiers with which Windows registers them.
struct DocumentTypesTests {
    @Test func `The values of AppIdentity make types`() {
        // As sd-cli bundle writes them.
        let values: [(name: String, extensions: [String], mimeType: String?, iconID: UInt16?)] = [
            (name: "Vending", extensions: ["vending", "vend"], mimeType: "application/x-vending", iconID: 101),
            (name: "Coins", extensions: ["coins"], mimeType: nil, iconID: nil),
        ]
        #expect(values.map(DocumentType.init) == [
            DocumentType(
                "Vending",
                extensions: ["vending", "vend"],
                mimeType: "application/x-vending",
                iconID: 101
            ),
            DocumentType("Coins", extensions: ["coins"]),
        ])
    }

    @Test(arguments: ["", ".png", "*", "a/b", #"a\b"#, "a b"])
    func `An extension that isn't one is a programming error and left out`(fileExtension: String) {
        let errors = ProgrammingErrorRecorder()
        let type = ProgrammingErrors.$recorder.withValue(errors) {
            DocumentType("Images", extensions: ["png", fileExtension])
        }
        #expect(type.extensions == ["png"])
        #expect(errors.messages.count == 1)
    }

    @Test func `A ProgID is the application's identifier and the extension`() {
        let progID = ProgID.make(applicationID: "org.swiftduet.duetpaint", fileExtension: "dpaint")
        #expect(progID == "org.swiftduet.duetpaint.dpaint")
    }

    @Test(arguments: [
        ("org.example.my-app", "png"),
        ("org.example.my_app", "png"),
        ("org.example.app", "c++"),
        ("org.example.a.very.long.identifier", "document"),
    ])
    func `A ProgID that Windows doesn't allow is a digest`(applicationID: String, fileExtension: String) {
        let progID = ProgID.make(applicationID: applicationID, fileExtension: fileExtension)
        #expect(progID.hasPrefix("SwiftDuet."))
        #expect(progID.count <= ProgID.maximumLength)
        #expect(progID.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == ".") })
        #expect(progID == ProgID.make(applicationID: applicationID, fileExtension: fileExtension.uppercased()))
        #expect(progID != ProgID.make(applicationID: applicationID, fileExtension: "other"))
    }
}
