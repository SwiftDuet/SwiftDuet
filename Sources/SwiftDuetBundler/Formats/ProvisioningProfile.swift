import Foundation
#if canImport(CryptoKit)
    import CryptoKit
#endif

// MARK: - ProvisioningProfile

/// A macOS provisioning profile, as `security cms -D` decodes it: which application and team it's for, until when, the
/// certificates that may sign with it, and the entitlements it allows.
///
/// `sd-cli bundle` embeds the profile of `Signature.ProvisioningProfile` as `Contents/embedded.provisionprofile`, after
/// checking it against the profile of `Distribute.yaml` before building.
struct ProvisioningProfile {
    /// The profile's name, as Apple's developer site shows it.
    let name: String
    /// The team's identifier, such as `ABCDE12345`.
    let teamIdentifier: String
    /// The application identifier it's for, such as `ABCDE12345.org.example.app` or `ABCDE12345.*`.
    let applicationIdentifier: String
    /// When it expires.
    let expirationDate: Date
    /// The entitlements it allows.
    let entitlements: [String: Any]
    /// The SHA-1 hashes, in upper-case hexadecimal, of the certificates that may sign with it.
    let certificateHashes: [String]
    /// The platforms it's for, such as `OSX`.
    let platforms: [String]
    /// What kind of distribution it's for.
    let kind: Kind

    /// The kind of distribution a profile is for.
    enum Kind: Equatable {
        /// Development: only on the Macs it lists.
        case development
        /// Developer ID: on any Mac, outside the App Store.
        case developerID
        /// The Mac App Store.
        case appStore

        /// How messages name it.
        var description: String {
            switch self {
            case .development: "a development profile"
            case .developerID: "a Developer ID profile"
            case .appStore: "a Mac App Store profile"
            }
        }
    }

    /// Reads a decoded profile.
    ///
    /// - Parameters:
    ///   - data: The property list that `security cms -D` writes.
    ///   - path: The profile's path, for the messages.
    /// - Throws: ``BundlerError`` if it isn't a provisioning profile.
    init(decoded data: Data, path: String) throws(BundlerError) {
        guard let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let expirationDate = plist["ExpirationDate"] as? Date else {
            throw BundlerError("\(path) isn't a provisioning profile")
        }
        let team = (plist["TeamIdentifier"] as? [String])?.first
            ?? entitlements["com.apple.developer.team-identifier"] as? String
        guard let team, let application = entitlements["com.apple.application-identifier"] as? String else {
            throw BundlerError("\(path) is a provisioning profile without its team or its application identifier")
        }
        name = plist["Name"] as? String ?? path
        teamIdentifier = team
        applicationIdentifier = application
        self.expirationDate = expirationDate
        self.entitlements = entitlements
        certificateHashes = (plist["DeveloperCertificates"] as? [Data] ?? []).compactMap(Self.sha1)
        platforms = plist["Platform"] as? [String] ?? []
        if let devices = plist["ProvisionedDevices"] as? [String], !devices.isEmpty {
            kind = .development
        }
        else if plist["ProvisionsAllDevices"] as? Bool == true {
            kind = .developerID
        }
        else {
            kind = .appStore
        }
    }

    /// Decodes the profile at `path` with `security cms -D`.
    ///
    /// - Parameters:
    ///   - path: Absolute path of the `.provisionprofile` file.
    ///   - security: Path of the `security` tool.
    /// - Returns: The decoded profile.
    /// - Throws: ``BundlerError`` if `security` can't decode it, or it isn't a provisioning profile.
    static func decode(_ path: String, security: String) throws(BundlerError) -> ProvisioningProfile {
        let outcome = try Subprocess.complete(security, ["cms", "-D", "-i", path])
        guard outcome.succeeded else {
            throw BundlerError("\(path) isn't a provisioning profile that security cms can decode: \(outcome.errors)")
        }
        return try ProvisioningProfile(decoded: Data(outcome.output.utf8), path: path)
    }

    /// The upper-case hexadecimal SHA-1 hash of a certificate, as `security find-identity` shows it.
    private static func sha1(_ certificate: Data) -> String? {
        #if canImport(CryptoKit)
            Insecure.SHA1.hash(data: certificate).map { String(format: "%02X", $0) }.joined()
        #else
            nil
        #endif
    }

    // MARK: Checking

    /// Returns the entitlements that an application signed with the profile must have, which `sd-cli bundle` adds.
    ///
    /// - Parameter appID: The profile's `AppID`, which a wildcard profile doesn't name.
    /// - Returns: The application identifier, `TEAMID.AppID`, and the team identifier.
    func identifierEntitlements(appID: String) -> [String: Any] {
        [
            "com.apple.application-identifier": "\(teamIdentifier).\(appID)",
            "com.apple.developer.team-identifier": teamIdentifier,
        ]
    }

    /// Checks that the profile can sign the application: that it's for macOS and for `distribution`, hasn't expired, is
    /// for `appID`, includes the signing certificate, and allows every entitlement asked for.
    ///
    /// - Parameters:
    ///   - appID: The profile's `AppID`.
    ///   - distribution: The profile's channel.
    ///   - certificateHash: The SHA-1 hash of the signing identity's certificate, or `nil` if unknown.
    ///   - requested: The entitlements the application is signed with.
    ///   - now: The current date.
    ///   - path: Dot-separated path of `Signature.ProvisioningProfile` for diagnostics.
    /// - Throws: ``BundlerError`` at the first thing that doesn't match.
    func check(
        appID: String,
        distribution: MacOSDistribution,
        certificateHash: String?,
        requested: [String: Any],
        now: Date = Date(),
        path: String
    ) throws(BundlerError) {
        if !platforms.isEmpty, !platforms.contains("OSX") {
            throw BundlerError("""
            \(path), "\(name)", is for \(platforms.joined(separator: ", ")), not for macOS
            """)
        }
        let required: ProvisioningProfile.Kind? = switch distribution {
        case .internal: nil
        case .developerID: .developerID
        case .appStore: .appStore
        }
        if let required, kind != required {
            throw BundlerError("""
            \(path), "\(name)", is \(kind.description), and Distribution: \(distribution.rawValue) needs \
            \(required.description)
            """)
        }
        guard expirationDate > now else {
            throw BundlerError("""
            \(path), "\(name)", expired on \(Self.day(of: expirationDate)): download it again from Apple's developer \
            site
            """)
        }
        let wanted = "\(teamIdentifier).\(appID)"
        guard Self.matches(applicationIdentifier, wanted) else {
            throw BundlerError("""
            \(path), "\(name)", is for \(applicationIdentifier), and the AppID is \(appID): the profile needs \
            \(wanted)
            """)
        }
        if let certificateHash, !certificateHashes.isEmpty, !certificateHashes.contains(certificateHash.uppercased()) {
            throw BundlerError("""
            \(path), "\(name)", doesn't include the certificate of the signing identity: make the profile again \
            with that certificate, or sign with one it includes
            """)
        }
        let refused = Self.refusedEntitlements(requested, allowed: entitlements)
        guard refused.isEmpty else {
            throw BundlerError("""
            \(path), "\(name)", doesn't allow \(refused.joined(separator: ", ")): add the capability to the \
            identifier on Apple's developer site and download the profile again, or remove the entitlement
            """)
        }
    }

    /// Returns the keys of `requested` that a profile allowing `allowed` doesn't, sorted.
    ///
    /// The `com.apple.security` entitlements, of the sandbox and the hardened runtime, aren't in profiles and need no
    /// permission; the others must be in `allowed`, with a value that covers the requested one, where `*` at the end of
    /// an allowed string matches any ending.
    ///
    /// - Parameters:
    ///   - requested: The entitlements asked for.
    ///   - allowed: The profile's entitlements.
    /// - Returns: The keys refused.
    static func refusedEntitlements(_ requested: [String: Any], allowed: [String: Any]) -> [String] {
        requested.keys.filter { key in
            guard !key.hasPrefix("com.apple.security.") else {
                return false
            }
            guard let permitted = allowed[key] else {
                // An entitlement set to false asks for nothing.
                return requested[key] as? Bool != false
            }
            return !covers(permitted, requested[key] as Any)
        }
        .sorted()
    }

    /// Whether an allowed entitlement value permits a requested one.
    private static func covers(_ permitted: Any, _ requested: Any) -> Bool {
        let patterns: [String] = (permitted as? [String]) ?? (permitted as? String).map { [$0] } ?? []
        if let wanted = requested as? String {
            return patterns.contains { matches($0, wanted) }
        }
        if let wanted = requested as? [String] {
            return wanted.allSatisfy { value in patterns.contains { matches($0, value) } }
        }
        if let wanted = requested as? Bool {
            return !wanted || (permitted as? Bool) == true || !patterns.isEmpty
        }
        return true
    }

    /// Whether `pattern` matches `value`: equal, or `*` at its end matching any ending.
    static func matches(_ pattern: String, _ value: String) -> Bool {
        pattern == value || (pattern.hasSuffix("*") && value.hasPrefix(pattern.dropLast()))
    }

    /// Formats a date for the messages, as `2026-12-17`, in UTC, as Apple's developer site shows them.
    private static func day(of date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    // MARK: Signing identities

    /// Returns the SHA-1 hash of the certificate of the identity named `identity`, from the output of `security
    /// find-identity`, whose lines look like `1) 0123…CDEF "Apple Distribution: Example (ABCDE12345)"`.
    ///
    /// A hash matches whatever the case of its letters. A name matches the identity of that whole name, or else the
    /// first whose name starts with it, as `codesign` takes the start of a name.
    ///
    /// - Parameters:
    ///   - identity: The identity's name, or its hash.
    ///   - output: The output of `security find-identity -v`.
    /// - Returns: The hash in upper case, or `nil` if `output` doesn't list it.
    static func certificateHash(of identity: String, in output: String) -> String? {
        var startingWithIdentity: String?
        for line in output.split(separator: "\n") {
            let words = line.split(separator: " ", omittingEmptySubsequences: true)
            guard let hash = words.first(where: { SigningIdentity.isHash(String($0)) })?.uppercased() else {
                continue
            }
            if SigningIdentity.isHash(identity) {
                if hash == identity.uppercased() {
                    return hash
                }
            }
            else if line.contains("\"\(identity)\"") {
                return hash
            }
            else if startingWithIdentity == nil, line.contains("\"\(identity)") {
                startingWithIdentity = hash
            }
        }
        return startingWithIdentity
    }
}
