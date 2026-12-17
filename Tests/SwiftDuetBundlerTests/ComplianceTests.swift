@testable import SwiftDuetBundler
import Testing

/// The compliance check of `MacOSAppBundle`: the required-reason APIs it finds in the tools' output, and the usage
/// descriptions it requires.
struct ComplianceTests {
    /// What `nm -u -j` prints for a universal executable.
    private static let nmOutput = """
    
    /Example.app/Contents/MacOS/Example (for architecture x86_64):
    _NSFileModificationDate
    _OBJC_CLASS_$_NSUserDefaults
    _objc_msgSend
    _stat$INODE64
    
    /Example.app/Contents/MacOS/Example (for architecture arm64):
    _NSFileModificationDate
    _OBJC_CLASS_$_NSUserDefaults
    _getattrlist
    _objc_msgSend
    _stat
    """

    /// What `otool -v -s __TEXT __objc_methname` prints.
    private static let otoolOutput = """
    /Example.app/Contents/MacOS/Example (architecture arm64):
    Contents of (__TEXT,__objc_methname) section
    0000000100004f20  init
    0000000100004f25  systemUptime
    0000000100004f32  initWithFrame:styleMask:
    """

    @Test func `The tools' output gives the imported symbols and the selectors`() {
        let symbols = MacOSCompliance.importedSymbols(inNMOutput: Self.nmOutput)
        #expect(symbols == [
            "_NSFileModificationDate",
            "_OBJC_CLASS_$_NSUserDefaults",
            "_objc_msgSend",
            "_stat$INODE64",
            "_getattrlist",
            "_stat",
        ])
        #expect(MacOSCompliance.selectors(inOtoolOutput: Self.otoolOutput) == [
            "init",
            "systemUptime",
            "initWithFrame:styleMask:",
        ])
    }

    @Test func `Each undeclared category lists the APIs that use it`() {
        let undeclared = MacOSCompliance.undeclaredRequiredReasonAPIs(
            symbols: MacOSCompliance.importedSymbols(inNMOutput: Self.nmOutput),
            selectors: MacOSCompliance.selectors(inOtoolOutput: Self.otoolOutput),
            manifest: PrivacyManifest(accessedAPITypes: ["NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1"]])
        )
        #expect(undeclared.map(\.category) == [
            "NSPrivacyAccessedAPICategoryDiskSpace",
            "NSPrivacyAccessedAPICategoryFileTimestamp",
            "NSPrivacyAccessedAPICategorySystemBootTime",
        ])
        #expect(undeclared.map(\.apis) == [
            ["getattrlist"],
            ["NSFileModificationDate", "getattrlist", "stat"],
            ["systemUptime"],
        ])
    }

    @Test func `A category of getattrlist declares it, and declared categories give nothing`() {
        let manifest = PrivacyManifest(accessedAPITypes: [
            "NSPrivacyAccessedAPICategoryFileTimestamp": ["C617.1"],
            "NSPrivacyAccessedAPICategorySystemBootTime": ["35F9.1"],
            "NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1"],
        ])
        #expect(MacOSCompliance.undeclaredRequiredReasonAPIs(
            symbols: MacOSCompliance.importedSymbols(inNMOutput: Self.nmOutput),
            selectors: MacOSCompliance.selectors(inOtoolOutput: Self.otoolOutput),
            manifest: manifest
        ).isEmpty)
    }

    @Test func `Undeclared APIs are warnings that name the key to add`() {
        let findings = MacOSCompliance.requiredReasonFindings([
            (category: "NSPrivacyAccessedAPICategorySystemBootTime", apis: ["mach_absolute_time"]),
        ])
        #expect(findings == [MacOSCompliance.Finding(isError: false, message: """
        the bundle calls mach_absolute_time, of the required-reason APIs of SystemBootTime, which its privacy \
        manifest doesn't declare: add the reason to PrivacyManifest.AccessedAPITypes.SystemBootTime, such as \
        SystemBootTime: [35F9.1], choosing it from Apple's list
        """)])
    }

    @Test func `An entitlement without its usage description is an error, except for Internal`() {
        let entitlements: [String: Any] = [
            "com.apple.security.app-sandbox": true,
            "com.apple.security.device.camera": true,
            "com.apple.security.device.audio-input": true,
            "com.apple.security.personal-information.location": false,
        ]
        let infoPlist: [String: Any] = ["NSMicrophoneUsageDescription": "To record your voice."]
        let findings = MacOSCompliance.usageDescriptionFindings(
            entitlements: entitlements,
            infoPlist: infoPlist,
            distribution: .appStore
        )
        #expect(findings.count == 1)
        #expect(findings.first?.isError == true)
        #expect(findings.first?.message.contains("""
        the bundle has the entitlement com.apple.security.device.camera without NSCameraUsageDescription
        """) == true)
        #expect(findings.first?.message.contains("Capabilities.Camera") == true)
        #expect(MacOSCompliance.usageDescriptionFindings(
            entitlements: entitlements,
            infoPlist: infoPlist,
            distribution: .internal
        ).allSatisfy { !$0.isError })
    }

    @Test func `Each entitlement of a protected resource maps to its resource`() {
        #expect(MacOSCapabilities.resourceOfEntitlement["com.apple.security.device.microphone"] == .microphone)
        #expect(MacOSCapabilities.resourceOfEntitlement["com.apple.security.device.bluetooth"] == .bluetooth)
        #expect(MacOSCapabilities.resourceOfEntitlement["com.apple.security.network.client"] == nil)
    }

    @Test func `Any of a resource's usage descriptions will do, and a blank one won't`() {
        let entitlements: [String: Any] = [
            "com.apple.security.personal-information.calendars": true,
            "com.apple.security.personal-information.location": true,
        ]
        let findings = MacOSCompliance.usageDescriptionFindings(
            entitlements: entitlements,
            infoPlist: [
                "NSCalendarsFullAccessUsageDescription": "To show your events.",
                "NSLocationUsageDescription": "  ",
            ],
            distribution: .developerID
        )
        #expect(findings.count == 1)
        #expect(findings.first?.message.contains("""
        com.apple.security.personal-information.location without NSLocationUsageDescription or \
        NSLocationWhenInUseUsageDescription
        """) == true)
    }
}
