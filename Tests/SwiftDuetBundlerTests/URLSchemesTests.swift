@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing

/// A profile's `URLSchemes`: how it's checked, and what each format and the mailbox make of it.
struct URLSchemesTests {
    /// The profile `name` of a configuration file's text.
    private func profile(_ yaml: String, named name: String) throws(BundlerError) -> Profile {
        var warnings: [String] = []
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: yaml, file: "Distribute.yaml"))
            .profile(named: name, warnings: &warnings)
        #expect(warnings.isEmpty)
        return profile
    }

    /// A profile `Linux` with the given schemes, and the given lines, indented by four spaces, in its
    /// `LinuxElfFolder`.
    private func linuxProfile(_ schemes: String, folder lines: String = "") throws(BundlerError)
    -> (Profile, LinuxElfFolderOptions) {
        let profile = try profile("""
        Linux:
          AppID: org.example.app
          Name: Example
          Version: "1.2.3"
          URLSchemes: \(schemes)
          LinuxElfFolder:\(lines.isEmpty ? " {}" : "\n" + lines)
        """, named: "Linux")
        guard case let .linuxElfFolder(options) = profile.format else {
            throw BundlerError("the format isn't LinuxElfFolder")
        }
        return (profile, options)
    }

    /// The error that reading a profile `Linux` with the given schemes throws, or `nil`.
    private func error(schemes: String) -> String? {
        do {
            _ = try linuxProfile(schemes)
            return nil
        }
        catch {
            return error.message
        }
    }

    // MARK: The profile

    @Test func `The schemes are read in order, without repetitions, and none by default`() throws {
        #expect(try linuxProfile("[myapp, my-app.beta+1, MyApp]").0.urlSchemes == ["myapp", "my-app.beta+1"])
        let none = try profile("""
        Linux:
          AppID: org.example.app
          Name: Example
          Version: "1.2.3"
          LinuxElfFolder: {}
        """, named: "Linux")
        #expect(none.urlSchemes.isEmpty)
    }

    @Test(arguments: ["1app", "my_app", "my app", "café", "-app"])
    func `A scheme that RFC 3986 doesn't allow is an error`(scheme: String) {
        #expect(error(schemes: "[\"\(scheme)\"]")?.contains("Linux.URLSchemes has \"\(scheme)\"") == true)
    }

    @Test(arguments: ["http", "HTTPS", "file", "mailto"])
    func `The browser's schemes are an error`(scheme: String) {
        #expect(error(schemes: "[\(scheme)]")?.contains("which is the browser's") == true)
    }

    // MARK: macOS

    @Test func `Info.plist declares the schemes, under the application's identifier, unless InfoPlist replaces them`()
    throws {
        func infoPlist(_ lines: String) throws -> [String: Any] {
            let profile = try profile("""
            Mac:
              AppID: org.example.app
              Name: Example
              Version: "1.2.3"
              URLSchemes: [myapp, other]
              MacOSAppBundle:\(lines)
            """, named: "Mac")
            guard case let .macOSAppBundle(options) = profile.format else {
                throw BundlerError("the format isn't MacOSAppBundle")
            }
            return try MacOSAppBundle.infoPlist(
                profile: profile,
                options: options,
                version: AppVersion("1.2.3"),
                executableName: "Example",
                minimumSystemVersion: "14.0",
                iconKeys: [:]
            )
        }

        let types = try infoPlist(" {}")["CFBundleURLTypes"] as? [[String: Any]]
        #expect(types?.count == 1)
        #expect(types?.first?["CFBundleURLName"] as? String == "org.example.app")
        #expect(types?.first?["CFBundleURLSchemes"] as? [String] == ["myapp", "other"])

        let replaced = try infoPlist("""
        
            InfoPlist:
              CFBundleURLTypes: [{ CFBundleURLSchemes: [mine] }]
        """)["CFBundleURLTypes"] as? [[String: Any]]
        #expect(replaced?.first?["CFBundleURLSchemes"] as? [String] == ["mine"])
        #expect(replaced?.first?["CFBundleURLName"] == nil)
    }

    // MARK: Linux

    @Test func `The desktop entry passes the URLs to Exec, and lists each scheme's handler in MimeType`() throws {
        let (profile, options) = try linuxProfile("[myapp, other]")
        let text = try LinuxElfFolder.desktopEntry(
            profile: profile,
            options: options,
            version: AppVersion("1.2.3"),
            executableName: "Example App"
        )
        #expect(text == """
        [Desktop Entry]
        Type=Application
        Name=Example
        Exec="Example App" %U
        Terminal=false
        StartupWMClass=Example App
        X-AppVersion=1.2.3
        MimeType=x-scheme-handler/myapp;x-scheme-handler/other;
        
        """)
    }

    @Test func `DesktopEntry's Exec stays, and its MimeType gets the handlers it doesn't have`() throws {
        func lines(of yaml: String) throws -> [Substring] {
            let (profile, options) = try linuxProfile("[myapp, other]", folder: yaml)
            return try LinuxElfFolder.desktopEntry(
                profile: profile,
                options: options,
                version: AppVersion("1.2.3"),
                executableName: "example"
            ).split(separator: "\n")
        }

        let list = try lines(of: """
            DesktopEntry:
              Exec: example --open %u
              MimeType: [text/plain, x-scheme-handler/other]
        """)
        #expect(list.contains("Exec=example --open %u"))
        #expect(list.contains("MimeType=text/plain;x-scheme-handler/other;x-scheme-handler/myapp;"))

        // A text without the last semicolon, as people write it.
        let text = try lines(of: """
            DesktopEntry:
              MimeType: text/plain
        """)
        #expect(text.contains("MimeType=text/plain;x-scheme-handler/myapp;x-scheme-handler/other;"))
    }

    // MARK: The mailbox

    @Test func `AppIdentity has the schemes, an empty array without them`() throws {
        let version = try AppVersion("1.2.3")
        let (withSchemes, _) = try linuxProfile("[myapp, other]")
        let text = Mailbox.source(for: withSchemes, version: version, module: "SDBundlerMailbox")
        #expect(text.contains(#"public static let urlSchemes: [String] = ["myapp", "other"]"#))

        let (withoutSchemes, _) = try linuxProfile("[]")
        let empty = Mailbox.source(for: withoutSchemes, version: version, module: "SDBundlerMailbox")
        #expect(empty.contains("public static let urlSchemes: [String] = []"))
    }
}
