import Foundation

// MARK: - Git

/// The git repository of the package, read with the `git` command.
struct Git: GitRepository {
    /// The path of the `git` program.
    let executable: String
    /// A directory in the repository: the package's.
    let directory: String

    /// The latest tag reachable from `HEAD`, from `git describe --tags --abbrev=0`.
    func latestTag() throws(BundlerError) -> String {
        do {
            return try Subprocess.run(executable, ["describe", "--tags", "--abbrev=0"], in: directory)
                .trimmingWhitespace()
        }
        catch {
            throw BundlerError("#GitTag needs a git tag, and \(directory) has none: \(error.message)")
        }
    }

    /// The 12-character hash of `HEAD`, from `git rev-parse --short=12 HEAD`.
    func shortCommitHash() throws(BundlerError) -> String {
        do {
            return try Subprocess.run(executable, ["rev-parse", "--short=12", "HEAD"], in: directory)
                .trimmingWhitespace()
        }
        catch {
            throw BundlerError("#GitCommit needs a git commit in \(directory): \(error.message)")
        }
    }
}
