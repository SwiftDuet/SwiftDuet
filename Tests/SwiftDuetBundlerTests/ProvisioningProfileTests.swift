@testable import SwiftDuetBundler
import Foundation
import Testing

/// `Signature.ProvisioningProfile`: what `sd-cli bundle` reads from a decoded profile, and its checks against the
/// profile of `Distribute.yaml`.
struct ProvisioningProfileTests {
    /// The decoded property list of a Mac App Store profile for `ABCDE12345.org.example.app`, which expires in 2030 and
    /// allows iCloud's containers under `iCloud.org.example.`.
    private static func decoded(
        applicationIdentifier: String = "ABCDE12345.org.example.app",
        devices: [String]? = nil,
        allDevices: Bool = false,
        platform: String = "OSX",
        certificate: Data = Data("certificate".utf8)
    ) -> Data {
        var plist: [String: Any] = [
            "Name": "Example Store",
            "TeamIdentifier": ["ABCDE12345"],
            "ExpirationDate": Date(timeIntervalSince1970: 1_893_456_000),
            "Platform": [platform],
            "DeveloperCertificates": [certificate],
            "Entitlements": [
                "com.apple.application-identifier": applicationIdentifier,
                "com.apple.developer.team-identifier": "ABCDE12345",
                "com.apple.developer.icloud-container-identifiers": ["iCloud.org.example.*"],
                "keychain-access-groups": ["ABCDE12345.*"],
            ] as [String: Any],
        ]
        if let devices {
            plist["ProvisionedDevices"] = devices
        }
        if allDevices {
            plist["ProvisionsAllDevices"] = true
        }
        return (try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)) ?? Data()
    }

    /// The SHA-1 hash of `Data("certificate".utf8)`, in upper case.
    private static let certificateHash = "735AD571C189D7BA84464BF4A9F1D2280175B128"

    /// A date before the fixtures expire.
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Checks the profile decoded from `data` against the given values, returning the error's message or `nil`.
    private func check(
        _ data: Data,
        appID: String = "org.example.app",
        distribution: MacOSDistribution = .appStore,
        certificateHash: String? = nil,
        requested: [String: Any] = [:],
        now: Date = Self.now
    ) -> String? {
        do {
            let profile = try ProvisioningProfile(decoded: data, path: "Store.provisionprofile")
            try profile.check(
                appID: appID,
                distribution: distribution,
                certificateHash: certificateHash,
                requested: requested,
                now: now,
                path: "Mac.MacOSAppBundle.Signature.ProvisioningProfile"
            )
            return nil
        }
        catch {
            return error.message
        }
    }

    @Test func `A decoded profile gives its team, its identifier, its kind and its certificates' hashes`() throws {
        let profile = try ProvisioningProfile(decoded: Self.decoded(), path: "Store.provisionprofile")
        #expect(profile.name == "Example Store")
        #expect(profile.teamIdentifier == "ABCDE12345")
        #expect(profile.applicationIdentifier == "ABCDE12345.org.example.app")
        #expect(profile.kind == .appStore)
        #expect(profile.platforms == ["OSX"])
        #expect(try ProvisioningProfile(decoded: Self.decoded(devices: ["A"]), path: "p").kind == .development)
        #expect(try ProvisioningProfile(decoded: Self.decoded(allDevices: true), path: "p").kind == .developerID)
        #if canImport(CryptoKit)
            #expect(profile.certificateHashes == [Self.certificateHash])
        #endif
        #expect(throws: BundlerError("Bad.provisionprofile isn't a provisioning profile")) {
            try ProvisioningProfile(decoded: Data("<plist/>".utf8), path: "Bad.provisionprofile")
        }
    }

    @Test func `The application's identifiers come from the team and the AppID`() throws {
        let profile = try ProvisioningProfile(
            decoded: Self.decoded(applicationIdentifier: "ABCDE12345.*"),
            path: "Store.provisionprofile"
        )
        let identifiers = profile.identifierEntitlements(appID: "org.example.app")
        #expect(identifiers["com.apple.application-identifier"] as? String == "ABCDE12345.org.example.app")
        #expect(identifiers["com.apple.developer.team-identifier"] as? String == "ABCDE12345")
    }

    @Test func `A matching profile passes, and a wildcard profile matches any AppID under it`() {
        #expect(check(Self.decoded()) == nil)
        #expect(check(Self.decoded(applicationIdentifier: "ABCDE12345.org.example.*"), appID: "org.example.app2")
            == nil)
        #expect(check(Self.decoded(), appID: "org.example.other")?.contains("""
        is for ABCDE12345.org.example.app, and the AppID is org.example.other
        """) == true)
    }

    @Test func `An expired profile, or one for another platform or channel, is an error`() {
        #expect(check(Self.decoded(), now: Date(timeIntervalSince1970: 1_900_000_000))?
            .contains("expired on 2030-01-01") == true)
        #expect(check(Self.decoded(platform: "iOS"))?.contains("is for iOS, not for macOS") == true)
        #expect(check(Self.decoded(devices: ["A"]))?.contains("""
        is a development profile, and Distribution: AppStore needs a Mac App Store profile
        """) == true)
        #expect(check(Self.decoded(), distribution: .developerID)?.contains("needs a Developer ID profile") == true)
        #expect(check(Self.decoded(devices: ["A"]), distribution: .internal) == nil)
    }

    @Test func `The signing certificate must be one of the profile's`() {
        #if canImport(CryptoKit)
            #expect(check(Self.decoded(), certificateHash: Self.certificateHash.lowercased()) == nil)
            #expect(check(Self.decoded(), certificateHash: String(repeating: "0", count: 40))?
                .contains("doesn't include the certificate of the signing identity") == true)
        #endif
    }

    @Test func `Every entitlement but the sandbox's must be allowed, with wildcards`() {
        #expect(check(Self.decoded(), requested: [
            "com.apple.security.app-sandbox": true,
            "com.apple.developer.icloud-container-identifiers": ["iCloud.org.example.app"],
            "keychain-access-groups": ["ABCDE12345.org.example.app"],
        ]) == nil)
        #expect(check(Self.decoded(), requested: [
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.other"],
            "com.apple.developer.associated-domains": ["applinks:example.com"],
        ])?.contains("""
        doesn't allow com.apple.developer.associated-domains, com.apple.developer.icloud-container-identifiers
        """) == true)
    }

    @Test func `The hash of an identity comes from security find-identity`() {
        let output = """
          1) 0123456789ABCDEF0123456789ABCDEF01234567 "Apple Distribution: Example (ABCDE12345)"
          2) 1111111111111111111111111111111111111111 "Apple Distribution: Example (ABCDE12345) 2"
          3) 89ABCDEF0123456789ABCDEF0123456789ABCDEF "3rd Party Mac Developer Installer: Example (ABCDE12345)"
             3 valid identities found
        """
        // The whole name wins over a longer one that starts with it, whichever comes first.
        #expect(ProvisioningProfile.certificateHash(of: "Apple Distribution: Example (ABCDE12345) 2", in: output)
            == "1111111111111111111111111111111111111111")
        #expect(ProvisioningProfile.certificateHash(of: "Apple Distribution: Example (ABCDE12345)", in: output)
            == "0123456789ABCDEF0123456789ABCDEF01234567")
        #expect(ProvisioningProfile.certificateHash(of: "3rd Party Mac Developer Installer", in: output)
            == "89ABCDEF0123456789ABCDEF0123456789ABCDEF")
        #expect(ProvisioningProfile.certificateHash(of: "Developer ID Application", in: output) == nil)
        // A hash must be in the keychain too, whatever the case of its letters.
        #expect(ProvisioningProfile.certificateHash(of: "89abcdef0123456789abcdef0123456789abcdef", in: output)
            == "89ABCDEF0123456789ABCDEF0123456789ABCDEF")
        #expect(ProvisioningProfile.certificateHash(of: "abcdef0123456789abcdef0123456789abcdef01", in: output) == nil)
    }

    @Test func `An entitlement set to false needs no permission`() {
        #expect(ProvisioningProfile.refusedEntitlements(
            ["com.apple.developer.associated-domains": false, "com.apple.developer.aps-environment": true],
            allowed: [:]
        ) == ["com.apple.developer.aps-environment"])
    }
}
