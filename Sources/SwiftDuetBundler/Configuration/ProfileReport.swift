import Foundation

// MARK: - ProfileReport

/// What ``ProfileDocument/check(_:configurationDirectory:git:environment:)`` finds in a profile, with the messages that
/// `sd-cli bundle` prints for it.
///
/// ```swift
/// let document = try ProfileDocument(ConfigMapping.parsing(yaml: text, file: "Distribute.yaml"))
/// let report = document.check("Mac", configurationDirectory: "/Projects/UUIDBar")
/// report.errors      // [the profile Mac needs AppID, in itself or in a parent]
/// report.warnings    // ["Mac.Nmae isn't a key that sd-cli bundle knows, and is ignored; did you mean Name?"]
/// ```
public struct ProfileReport: Equatable, Sendable {
    /// What would stop `sd-cli bundle` before it builds. The profile's keys and values give at most one, the first; the
    /// files that it names, once they're right, one each.
    public var errors: [BundlerError]
    /// What `sd-cli bundle` would warn about before it builds.
    public var warnings: [String]
    /// The profile with its parents' values and its macros replaced, or `nil` if it's virtual or its keys or values
    /// have an error.
    public var profile: Profile?

    /// Creates a report.
    ///
    /// - Parameters:
    ///   - errors: What would stop `sd-cli bundle`.
    ///   - warnings: What it would warn about.
    ///   - profile: The profile, or `nil`.
    public init(errors: [BundlerError] = [], warnings: [String] = [], profile: Profile? = nil) {
        self.errors = errors
        self.warnings = warnings
        self.profile = profile
    }
}

// MARK: - Checking

public extension ProfileDocument {
    /// Checks a profile as `sd-cli bundle` does before it looks for tools and builds, on any platform, whatever the
    /// platform of the profile's format.
    ///
    /// It reads the files that the profile names, and runs git if a value has one of git's macros, but builds and
    /// writes
    /// nothing. A virtual profile, which gives values to others and makes nothing, has only its keys and the types of
    /// its values checked, because what it lacks may come from the profiles that inherit from it.
    ///
    /// What only a run finds out isn't in the report: the tools that are missing, the certificates, what the package
    /// has, and what's already in the output directory.
    ///
    /// - Parameters:
    ///   - name: The profile's name.
    ///   - configurationDirectory: Absolute path to the directory that the paths in the profile are relative to, the
    ///     first configuration file's.
    ///   - git: Where `#GitTag` and `#GitCommit` come from.
    ///   - environment: The environment variables that `($VAR)` reads, by default this process's.
    /// - Returns: The errors and the warnings, empty if there are none.
    func check(
        _ name: String,
        configurationDirectory: String,
        git: any GitRepository = NoGitRepository(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ProfileReport {
        var report = ProfileReport()
        do throws(BundlerError) {
            let values = try resolve(name)
            guard FormatKey.allCases.contains(where: { values[$0.rawValue] != nil }) else {
                try Schema.check(values, fields: Schema.profile, path: name, warnings: &report.warnings)
                return report
            }
            let profile = try profile(named: name, warnings: &report.warnings, git: git, environment: environment)
            let format = profile.distributableFormat(configurationDirectory: configurationDirectory)
            report.profile = profile
            report.warnings += format.profileWarnings
            report.errors = format.profileErrors
        }
        catch {
            report.errors = [error]
        }
        return report
    }
}

extension Profile {
    /// Returns the ``DistributableFormat`` that makes the profile's distributable.
    ///
    /// - Parameters:
    ///   - configurationDirectory: Absolute path to the directory that the paths in the profile are relative to.
    ///   - checksAppleCompliance: Whether a macOS bundle is checked against Apple's rules before it's signed.
    func distributableFormat(
        configurationDirectory: String,
        checksAppleCompliance: Bool = true
    ) -> any DistributableFormat {
        switch format {
        case let .macOSAppBundle(options):
            MacOSAppBundle(
                profile: self,
                options: options,
                configurationDirectory: configurationDirectory,
                checksAppleCompliance: checksAppleCompliance
            )
        case let .linuxElfFolder(options):
            LinuxElfFolder(profile: self, options: options, configurationDirectory: configurationDirectory)
        case let .windowsExeFolder(options):
            WindowsExeFolder(profile: self, options: options, configurationDirectory: configurationDirectory)
        }
    }
}

extension DistributableFormat {
    /// The warnings that depend on the profile alone, and not on the output directory or the package.
    var profileWarnings: [String] {
        warnings + profile.buildWarnings + (archive?.fileNameWarning(profile: profile.name).map { [$0] } ?? [])
    }

    /// The errors in the profile's version and in the files that it names, which stop ``Bundler`` before it looks for
    /// tools.
    var profileErrors: [BundlerError] {
        var errors: [BundlerError] = []
        do throws(BundlerError) {
            _ = try AppVersion(profile.version)
        }
        catch {
            errors.append(error)
        }
        for (key, path) in namedFiles where !FileSystem.exists(resolve(path)) {
            errors.append(BundlerError("\(profile.name).\(key) names \(resolve(path)), which doesn't exist"))
        }
        let (licences, key) = licencesToCopy
        // A file that doesn't exist has its error already.
        do throws(BundlerError) {
            try Licences.checkNoClash(Licences.copiedFiles(of: licences.filter(FileSystem.exists)), key: key)
        }
        catch {
            errors.append(error)
        }
        return errors
    }
}
