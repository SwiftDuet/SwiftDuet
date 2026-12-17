import Foundation
import SwiftParser
import SwiftSyntax

/// A Swift source file parsed by the generator.
final class SourceFile: Sendable {
    /// Canonical file path with symlinks resolved.
    let url: URL
    /// Parsed syntax tree.
    let tree: SourceFileSyntax
    /// Maps syntax offsets to line and column numbers.
    private let converter: SourceLocationConverter

    /// Parses `text` for the file at `url`.
    init(url: URL, text: String) {
        self.url = url
        tree = Parser.parse(source: text)
        converter = SourceLocationConverter(fileName: url.path, tree: tree)
    }

    /// Creates a diagnostic anchored at `node`, which must belong to this file's tree.
    func diagnostic(at node: some SyntaxProtocol, _ message: String) -> GeneratorDiagnostic {
        let location = node.startLocation(converter: converter)
        return .init(path: url.path, line: location.line, column: location.column, message: message)
    }
}
