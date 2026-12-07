import Foundation

// MARK: - URL + Paths

extension URL {
    /// The file URL with its symbolic links resolved and its path standardized, for the rules of the `be://` server.
    var platformResolvingSymlinksInPath: URL {
        standardizedFileURL.resolvingSymlinksInPath()
    }
}
