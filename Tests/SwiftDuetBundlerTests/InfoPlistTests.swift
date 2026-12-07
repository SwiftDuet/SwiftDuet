@testable import SwiftDuetBundler
import Foundation
import Testing

/// The `Info.plist` of `MacOSAppBundle`.
struct InfoPlistTests {
    /// A profile and its options, from a configuration file's text.
    private func profile(_ yaml: String) throws -> (Profile, MacOSAppBundleOptions) {
        var warnings: [String] = []
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: yaml, file: "Distribute.yaml"))
            .profile(named: "Mac", warnings: &warnings)
        guard case let .macOSAppBundle(options) = profile.format else {
            throw BundlerError("the format isn't MacOSAppBundle")
        }
        return (profile, options)
    }

    @Test func `The keys come from the profile, the icon and InfoPlist, in that order`() throws {
        let (profile, options) = try profile("""
        Mac:
          AppID: org.example.app
          Name: Example
          Version: "1.2.3"
          BuildNumber: 42
          Copyright: © Example
          MacOSAppBundle:
            Category: public.app-category.utilities
            InfoPlist:
              LSUIElement: true
              CFBundleDevelopmentRegion: pt
              Numbers: [1, 2.5, "3"]
              Nested: { A: x }
        """)
        let plist = try MacOSAppBundle.infoPlist(
            profile: profile,
            options: options,
            version: AppVersion("1.2.3-abc", git: NoRepository()),
            executableName: "Example",
            minimumSystemVersion: "14.0",
            iconKeys: ["CFBundleIconFile": "AppIcon"]
        )
        let expected: [String: Any] = [
            "CFBundleDevelopmentRegion": "pt",
            "CFBundleDisplayName": "Example",
            "CFBundleExecutable": "Example",
            "CFBundleIconFile": "AppIcon",
            "CFBundleIdentifier": "org.example.app",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": "Example",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.2.3",
            "CFBundleVersion": "42",
            "LSApplicationCategoryType": "public.app-category.utilities",
            "LSMinimumSystemVersion": "14.0",
            "LSUIElement": true,
            "NSHighResolutionCapable": true,
            "NSHumanReadableCopyright": "© Example",
            "NSPrincipalClass": "NSApplication",
            "Numbers": [1, 2.5, "3"] as [Any],
            "Nested": ["A": "x"],
        ]
        #expect(NSDictionary(dictionary: plist).isEqual(to: expected))
    }

    @Test func `Without a build number, CFBundleVersion is the whole version`() throws {
        let (profile, options) = try profile("""
        Mac:
          AppID: a
          Name: b
          Version: 1.0.0
          MacOSAppBundle: {}
        """)
        let plist = try MacOSAppBundle.infoPlist(
            profile: profile,
            options: options,
            version: AppVersion("1.0.0-beta.1", git: NoRepository()),
            executableName: "b",
            minimumSystemVersion: "14.0",
            iconKeys: [:]
        )
        #expect(plist["CFBundleVersion"] as? String == "1.0.0-beta.1")
        #expect(plist["CFBundleShortVersionString"] as? String == "1.0.0")
        #expect(plist["CFBundleIconFile"] == nil)
    }

    @Test func `A null in InfoPlist is an error`() throws {
        let (profile, options) = try profile("""
        Mac:
          AppID: a
          Name: b
          Version: 1.0.0
          MacOSAppBundle:
            InfoPlist: { Empty: }
        """)
        #expect(
            throws: BundlerError("Mac.MacOSAppBundle.InfoPlist.Empty has no value, which a property list can't hold")
        ) {
            try MacOSAppBundle.infoPlist(
                profile: profile,
                options: options,
                version: AppVersion("1.0.0", git: NoRepository()),
                executableName: "b",
                minimumSystemVersion: "14.0",
                iconKeys: [:]
            )
        }
    }
}

/// A repository for versions without macros.
private struct NoRepository: GitRepository {
    func latestTag() throws(BundlerError) -> String {
        throw BundlerError("no repository")
    }

    func shortCommitHash() throws(BundlerError) -> String {
        throw BundlerError("no repository")
    }
}
