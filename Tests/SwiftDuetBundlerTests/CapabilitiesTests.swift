@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing

/// `MacOSAppBundle.Capabilities`: the entitlements and usage descriptions it gives, and its errors and warnings.
struct CapabilitiesTests {
    /// A profile, `Mac`, signed ad hoc, whose format has the given lines, indented by four spaces.
    private func bundle(_ lines: String, warnings: inout [String]) throws(BundlerError) -> MacOSAppBundle {
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: """
        Mac:
          AppID: org.example.app
          Name: Example
          Version: 1.0.0
          MacOSAppBundle:
            Signature: { Identity: "-" }
        \(lines)
        """, file: "Distribute.yaml")).profile(named: "Mac", warnings: &warnings)
        guard case let .macOSAppBundle(options) = profile.format else {
            throw BundlerError("the format isn't MacOSAppBundle")
        }
        return .init(profile: profile, options: options, configurationDirectory: "/Project")
    }

    /// The bundle of a profile with the given lines, ignoring the warnings of its keys.
    private func bundle(_ lines: String) throws(BundlerError) -> MacOSAppBundle {
        var warnings: [String] = []
        return try bundle(lines, warnings: &warnings)
    }

    /// The names of `entitlements`, sorted.
    private func names(_ entitlements: [String: Any]) -> [String] {
        entitlements.keys.sorted()
    }

    @Test func `In the sandbox, each capability gives its entitlement`() throws {
        let bundle = try bundle("""
            Capabilities:
              Sandbox: true
              NetworkClient: true
              NetworkServer: false
              Printing: true
              UserSelectedFiles: ReadWrite
              Downloads: ReadOnly
              Microphone: To record your voice.
        """)
        #expect(try names(bundle.requestedEntitlements()) == [
            "com.apple.security.app-sandbox",
            "com.apple.security.device.audio-input",
            "com.apple.security.device.microphone",
            "com.apple.security.files.downloads.read-only",
            "com.apple.security.files.user-selected.read-write",
            "com.apple.security.network.client",
            "com.apple.security.print",
        ])
        #expect(try bundle.requestedEntitlements().values.allSatisfy { $0 as? Bool == true })
    }

    @Test func `Without the sandbox, only the protected resources give entitlements, for the hardened runtime`() throws {
        var warnings: [String] = []
        let bundle = try bundle("""
            Capabilities:
              NetworkClient: true
              Camera: To scan the code on your ticket.
              Bluetooth: To find your watch.
        """, warnings: &warnings)
        #expect(try names(bundle.requestedEntitlements()) == ["com.apple.security.device.camera"])
        #expect(bundle.warnings.contains { $0.contains("has NetworkClient, which only the App Sandbox restricts") })
    }

    @Test func `A protected resource's text is its usage description, which InfoPlist can replace`() throws {
        let bundle = try bundle("""
            Capabilities:
              Camera: To scan the code on your ticket.
              Location: To find the nearest shop.
            InfoPlist:
              NSLocationUsageDescription: To show the shops near you.
        """)
        let plist = try MacOSAppBundle.infoPlist(
            profile: bundle.profile,
            options: bundle.options,
            version: AppVersion("1.0.0"),
            executableName: "Example",
            minimumSystemVersion: "14.0",
            iconKeys: [:]
        )
        #expect(plist["NSCameraUsageDescription"] as? String == "To scan the code on your ticket.")
        #expect(plist["NSLocationUsageDescription"] as? String == "To show the shops near you.")
        #expect(plist["NSLocationWhenInUseUsageDescription"] as? String == "To find the nearest shop.")
    }

    @Test func `The entitlements' file goes over the capabilities, key by key`() throws {
        let directory = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(directory) }
        let file = directory.appendingPathComponent("App.entitlements")
        try FileSystem.write(
            PropertyListSerialization.data(
                fromPropertyList: [
                    "com.apple.security.network.client": false,
                    "com.apple.security.cs.allow-jit": true,
                ],
                format: .xml,
                options: 0
            ),
            to: file
        )
        var warnings: [String] = []
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: """
        Mac:
          AppID: org.example.app
          Name: Example
          Version: 1.0.0
          MacOSAppBundle:
            Signature: { Identity: "-", Entitlements: App.entitlements }
            Capabilities: { Sandbox: true, NetworkClient: true }
        """, file: "Distribute.yaml")).profile(named: "Mac", warnings: &warnings)
        guard case let .macOSAppBundle(options) = profile.format else {
            throw BundlerError("the format isn't MacOSAppBundle")
        }
        let entitlements = try MacOSAppBundle(profile: profile, options: options, configurationDirectory: directory)
            .requestedEntitlements()
        #expect(entitlements["com.apple.security.network.client"] as? Bool == false)
        #expect(entitlements["com.apple.security.cs.allow-jit"] as? Bool == true)
        #expect(entitlements["com.apple.security.app-sandbox"] as? Bool == true)
    }

    @Test func `Capabilities need a signature, and a usage description some text`() {
        var warnings: [String] = []
        #expect(throws: BundlerError(
            "Mac.MacOSAppBundle.Capabilities needs Signature, since entitlements are part of it: Identity: - signs ad hoc"
        )) {
            try ProfileDocument(ConfigMapping.parsing(yaml: """
            Mac:
              AppID: a
              Name: b
              Version: 1.0.0
              MacOSAppBundle:
                Capabilities: { Sandbox: true }
            """, file: "Distribute.yaml")).profile(named: "Mac", warnings: &warnings)
        }
        #expect(throws: BundlerError.self) {
            try bundle("""
                Capabilities: { Camera: "  " }
            """)
        }
    }

    @Test func `A misspelled capability gets a warning, and an access that isn't one is an error`() throws {
        var warnings: [String] = []
        _ = try bundle("""
            Capabilities: { NetworkClinet: true }
        """, warnings: &warnings)
        #expect(warnings == [
            """
            Mac.MacOSAppBundle.Capabilities.NetworkClinet isn't a key that sd-cli bundle knows, and is ignored; did \
            you mean NetworkClient?
            """,
        ])
        #expect(throws: BundlerError("Mac.MacOSAppBundle.Capabilities.Downloads must be one of ReadOnly, ReadWrite")) {
            try bundle("""
                Capabilities: { Downloads: true }
            """)
        }
    }

    @Test func `Apple Events in the sandbox warn that they need their targets`() throws {
        let bundle = try bundle("""
            Capabilities: { Sandbox: true, AppleEvents: To control Music. }
        """)
        #expect(bundle.warnings.contains { $0.contains("com.apple.security.scripting-targets") })
        #expect(try bundle.requestedEntitlements()["com.apple.security.automation.apple-events"] as? Bool == true)
    }
}
