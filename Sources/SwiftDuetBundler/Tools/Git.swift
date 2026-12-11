import Foundation

// MARK: - Git

/// The git repository of the package, read with the `git` command, which is found on the `PATH` only when a macro of
/// the profile asks git something.
struct Git: GitRepository {
    /// A directory in the repository: the package's.
    let directory: String

    /// The latest tag reachable from `HEAD`, from `git describe --tags --abbrev=0`.
    func latestTag() throws(BundlerError) -> String {
        let git = try executable()
        do {
            return try Subprocess.run(git, ["describe", "--tags", "--abbrev=0"], in: directory).trimmingWhitespace()
        }
        catch {
            throw BundlerError("#GitTag needs a git tag, and \(directory) has none: \(error.message)")
        }
    }

    /// The 12-character hash of `HEAD`, from `git rev-parse --short=12 HEAD`.
    func shortCommitHash() throws(BundlerError) -> String {
        let git = try executable()
        do {
            return try Subprocess.run(git, ["rev-parse", "--short=12", "HEAD"], in: directory).trimmingWhitespace()
        }
        catch {
            throw BundlerError("#GitCommit needs a git commit in \(directory): \(error.message)")
        }
    }

    /// The path of `git`, or the error that says how to get it.
    private func executable() throws(BundlerError) -> String {
        try Toolbox(finding: [.git]).path(of: .git)
    }
}
