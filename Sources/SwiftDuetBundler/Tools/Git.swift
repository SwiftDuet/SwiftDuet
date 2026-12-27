import Foundation

// MARK: - Git

/// ``GitRepository`` backed by the `git` CLI, looking up `git` on `PATH` lazily when a profile uses git macros.
///
/// ```swift
/// let commit = try Git(directory: "/Projects/UUIDBar").shortCommitHash()    // d5487fbb2c65
/// ```
public struct Git: GitRepository {
    /// Directory inside the package's git repository.
    public let directory: String

    /// Creates a source of git metadata, without running git.
    ///
    /// - Parameter directory: Absolute path to a directory inside the package's git repository.
    public init(directory: String) {
        self.directory = directory
    }

    /// Returns the latest tag reachable from `HEAD` via `git describe --tags --abbrev=0`.
    ///
    /// - Throws: ``BundlerError`` if git isn't on the `PATH`, or if no tag is reachable.
    public func latestTag() throws(BundlerError) -> String {
        let git = try executable()
        do {
            return try Subprocess.run(git, ["describe", "--tags", "--abbrev=0"], in: directory).trimmingWhitespace()
        }
        catch {
            throw BundlerError("#GitTag needs a git tag, and \(directory) has none: \(error.message)")
        }
    }

    /// Returns the 12-character short commit hash of `HEAD` via `git rev-parse --short=12 HEAD`.
    ///
    /// - Throws: ``BundlerError`` if git isn't on the `PATH`, or if the directory has no commit.
    public func shortCommitHash() throws(BundlerError) -> String {
        let git = try executable()
        do {
            return try Subprocess.run(git, ["rev-parse", "--short=12", "HEAD"], in: directory).trimmingWhitespace()
        }
        catch {
            throw BundlerError("#GitCommit needs a git commit in \(directory): \(error.message)")
        }
    }

    /// Resolves the `git` executable path via ``Toolbox``.
    private func executable() throws(BundlerError) -> String {
        try Toolbox(finding: [.git]).path(of: .git)
    }
}
