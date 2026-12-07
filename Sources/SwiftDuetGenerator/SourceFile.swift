import Foundation
import SwiftParser
import SwiftSyntax

/// A Swift file read by the generator.
final class SourceFile: Sendable {
    /// The file's real path, with symbolic links resolved.
    let url: URL
    /// The file's syntax tree.
    let tree: SourceFileSyntax
    /// Converts positions in the tree into lines and columns.
    private let converter: SourceLocationConverter

    /// Parses `text`, the contents of the file at `url`.
    init(url: URL, text: String) {
        self.url = url
        tree = Parser.parse(source: text)
        converter = SourceLocationConverter(fileName: url.path, tree: tree)
    }

    /// An error at `node`, which must belong to this file's tree.
    func diagnostic(at node: some SyntaxProtocol, _ message: String) -> GeneratorDiagnostic {
        let location = node.startLocation(converter: converter)
        return .init(path: url.path, line: location.line, column: location.column, message: message)
    }
}
