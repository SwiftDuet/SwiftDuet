import Foundation

// MARK: - URL + Paths

extension URL {
    /// Standardised file URL with all symbolic links resolved, used by the `be://` file server's path checks.
    var platformResolvingSymlinksInPath: URL {
        standardizedFileURL.resolvingSymlinksInPath()
    }
}
