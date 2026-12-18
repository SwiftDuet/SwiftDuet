@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing

/// Cross-platform build options, `*Building` blocks, Cassette constructor checks, and `MinimumSystemVersion` checks.
struct BuildOptionsTests {
    /// Parses a `Distribute.yaml` string and returns the resolved profile along with schema warnings.
    private func parse(_ yaml: String, named name: String) throws(BundlerError) -> (Profile, [String]) {
        var warnings: [String] = []
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: yaml, file: "Distribute.yaml"))
            .profile(named: name, warnings: &warnings)
        return (profile, warnings)
    }

    /// Returns the error message thrown by `body`, or `nil` if it succeeds.
    private func error(_ body: () throws(BundlerError) -> some Any) -> String? {
        do {
            _ = try body()
            return nil
        }
        catch {
            return error.message
        }
    }

    /// Minimal base YAML declaring one concrete profile per platform.
    private let baseYAML = """
    Base:
      AppID: org.example.app
      Name: Example
      Version: "1.2.3"
    "Mac: Base":
      MacOSAppBundle: {}
    "Linux: Base":
      LinuxElfFolder: {}
    "Windows: Base":
      WindowsExeFolder: {}
    """

    // MARK: Defaults (release vs debug)

    @Test func `Release builds turn on safe defaults while debug builds leave them off`() throws {
        let (macRelease, _) = try parse(baseYAML, named: "Mac")
        #expect(macRelease.build.effectiveDeadStrip(for: .release))
        #expect(macRelease.build.effectiveScrubBuildPaths(for: .release))
        #expect(macRelease.build.optimization == nil)
        #expect(macRelease.build.lto == .none)
        #expect(macRelease.build.debugSymbols == nil)
        #expect(macRelease.buildWarnings.isEmpty)
        #expect(macRelease.requiredBuildTools.isEmpty)

        let macArgs = macRelease.buildArguments(packageDirectory: "/Pkg", sourceDirectories: ["Sources"])
        #expect(macArgs.contains("--enable-dead-strip"))
        #expect(macArgs.contains("-file-prefix-map"))
        #expect(macArgs.contains("/Pkg/Sources=Sources"))
        #expect(macArgs.contains("-ffile-prefix-map=/Pkg/Sources=Sources"))
        #expect(macArgs.contains("-fmacro-prefix-map=/Pkg=."))

        let (macDebug, _) = try parse(baseYAML + "\n\"MacDebug: Mac\":\n  Configuration: debug\n", named: "MacDebug")
        #expect(!macDebug.build.effectiveDeadStrip(for: .debug))
        #expect(!macDebug.build.effectiveScrubBuildPaths(for: .debug))
        let debugArgs = macDebug.buildArguments(packageDirectory: "/Pkg", sourceDirectories: ["Sources"])
        #expect(debugArgs == ["--disable-dead-strip"])

        let (linuxRelease, _) = try parse(baseYAML, named: "Linux")
        let linuxArgs = linuxRelease.buildArguments(packageDirectory: "/Pkg", sourceDirectories: ["Sources"])
        #expect(linuxArgs.contains("--enable-dead-strip"))
        #expect(linuxArgs.contains("--as-needed"))
        #expect(linuxArgs.contains("relro"))
        #expect(linuxArgs.contains("now"))
        #expect(linuxArgs.contains("noexecstack"))

        let (linuxDebug, _) = try parse(
            baseYAML + "\n\"LinuxDebug: Linux\":\n  Configuration: debug\n",
            named: "LinuxDebug"
        )
        #expect(linuxDebug.buildArguments(packageDirectory: "/Pkg", sourceDirectories: ["Sources"])
            == ["--disable-dead-strip"])

        let (winRelease, _) = try parse(baseYAML, named: "Windows")
        let winArgs = winRelease.buildArguments(packageDirectory: "C:/Pkg", sourceDirectories: ["Sources"])
        #expect(winArgs.contains("--enable-dead-strip"))
        #expect(winArgs.contains("/OPT:REF"))
        #expect(winArgs.contains("/OPT:NOICF"))
        #expect(winArgs.contains("/DYNAMICBASE"))
        #expect(winArgs.contains("/NXCOMPAT"))
        #expect(winArgs.contains("/HIGHENTROPYVA"))
        #expect(winArgs.contains("/PDBALTPATH:%_PDB%"))
        #expect(winArgs.contains("-ffile-prefix-map=C:\\Pkg\\Sources=Sources"))

        let (winDebug, _) = try parse(
            baseYAML + "\n\"WinDebug: Windows\":\n  Configuration: debug\n",
            named: "WinDebug"
        )
        #expect(winDebug.buildArguments(packageDirectory: "C:/Pkg", sourceDirectories: ["Sources"])
            == ["--disable-dead-strip"])
    }

    // MARK: Optimization, CMO, LTO

    @Test func `Optimization, CrossModuleOptimization and LTO emit flags and warn on mismatches`() throws {
        let (sized, warnings) = try parse(baseYAML + """
        
        "Small: Mac":
          Optimization: size
          CrossModuleOptimization: true
          LTO: thin
        """, named: "Small")
        #expect(warnings.isEmpty)
        #expect(sized.buildWarnings.isEmpty)
        let args = sized.buildArguments(packageDirectory: "/Pkg", sourceDirectories: ["Sources"])
        #expect(args.contains("-Osize"))
        #expect(args.contains("-Os"))
        #expect(args.contains("-cross-module-optimization"))
        #expect(args.contains("--experimental-lto-mode=thin"))

        let (unchecked, _) = try parse(baseYAML + "\n\"Fast: Mac\":\n  Optimization: unchecked\n", named: "Fast")
        #expect(unchecked.buildWarnings.contains { $0.contains("runtime safety checks") })

        let (debugMismatch, _) = try parse(baseYAML + """
        
        "OddDebug: Mac":
          Configuration: debug
          Optimization: size
          LTO: full
        """, named: "OddDebug")
        #expect(debugMismatch.buildWarnings.contains { $0.contains("Configuration: debug with Optimization: size") })
        #expect(debugMismatch.buildWarnings.contains { $0.contains("LTO: full with Configuration: debug") })

        let (releaseNone, _) = try parse(baseYAML + """
        
        "UnoptRelease: Mac":
          Optimization: none
          CrossModuleOptimization: true
        """, named: "UnoptRelease")
        #expect(releaseNone.buildWarnings.contains { $0.contains("Configuration: release with Optimization: none") })
        #expect(releaseNone.buildWarnings.contains { $0.contains("CrossModuleOptimization has no effect") })
    }

    // MARK: Defines

    @Test func `Defines validates names, deduplicates and passes -D to Swift, C and C++`() throws {
        let (profile, _) = try parse(baseYAML + """
        
        "AppStore: Mac":
          Defines: [APP_STORE, _BETA_2, APP_STORE]
        """, named: "AppStore")
        #expect(profile.build.defines == ["APP_STORE", "_BETA_2"])
        let args = profile.buildArguments(packageDirectory: "/Pkg", sourceDirectories: ["Sources"])
        #expect(args.contains("-DAPP_STORE"))
        #expect(args.contains("-D_BETA_2"))
        #expect(args.filter { $0 == "-DAPP_STORE" }.count == 3)

        #expect(error { () throws(BundlerError) in
            try parse(baseYAML + "\n\"Bad: Mac\":\n  Defines: [-DFOO]\n", named: "Bad")
        }?.contains("without -D") == true)
        #expect(error { () throws(BundlerError) in
            try parse(baseYAML + "\n\"Bad: Mac\":\n  Defines: [FOO=1]\n", named: "Bad")
        }?.contains("not NAME=VALUE") == true)
        #expect(error { () throws(BundlerError) in
            try parse(baseYAML + "\n\"Bad: Mac\":\n  Defines: [123BAD]\n", named: "Bad")
        }?.contains("isn't a valid compilation condition name") == true)
    }

    // MARK: DebugSymbols

    @Test func `DebugSymbols selects tools, flags and Windows embedded warning`() throws {
        let (macSep, _) = try parse(baseYAML + "\n\"M: Mac\":\n  DebugSymbols: separate\n", named: "M")
        #expect(macSep.requiredBuildTools == [.dsymutil, .strip])
        let macSepArgs = macSep.buildArguments(packageDirectory: "/Pkg", sourceDirectories: ["Sources"])
        #expect(macSepArgs.contains("-debug-info-format"))
        #expect(macSepArgs.contains("dwarf"))
        #expect(macSepArgs.contains("-g"))

        let (macNone, _) = try parse(baseYAML + "\n\"M: Mac\":\n  DebugSymbols: none\n", named: "M")
        #expect(macNone.requiredBuildTools == [.strip])
        let macNoneArgs = macNone.buildArguments(packageDirectory: "/Pkg", sourceDirectories: ["Sources"])
        #expect(macNoneArgs.contains("-debug-info-format"))
        #expect(macNoneArgs.contains("none"))

        let (linuxSep, _) = try parse(baseYAML + "\n\"L: Linux\":\n  DebugSymbols: separate\n", named: "L")
        #expect(linuxSep.requiredBuildTools == [.objcopy, .strip])

        let (winSep, _) = try parse(baseYAML + "\n\"W: Windows\":\n  DebugSymbols: separate\n", named: "W")
        #expect(winSep.requiredBuildTools.isEmpty)
        let winSepArgs = winSep.buildArguments(packageDirectory: "C:/Pkg", sourceDirectories: ["Sources"])
        #expect(winSepArgs.contains("codeview"))
        #expect(winSepArgs.contains("/DEBUG"))

        let (winEmb, _) = try parse(baseYAML + "\n\"W: Windows\":\n  DebugSymbols: embedded\n", named: "W")
        #expect(winEmb.buildWarnings.contains { $0.contains("writes debug symbols to a .pdb file") })
    }

    // MARK: Sanitizers

    @Test func `Sanitizers prevents incompatible and App Store or Developer ID builds`() throws {
        let (debugSan, _) = try parse(baseYAML + """
        
        "QA: Mac":
          Configuration: debug
          Sanitizers: [address, undefined, address]
        """, named: "QA")
        #expect(debugSan.build.sanitizers == [.address, .undefined])
        #expect(debugSan.buildWarnings.isEmpty)
        let args = debugSan.buildArguments(packageDirectory: "/Pkg", sourceDirectories: ["Sources"])
        #expect(args.contains("--sanitize"))
        #expect(args.contains("address"))
        #expect(args.contains("undefined"))

        let (releaseSan, _) = try parse(baseYAML + "\n\"QA: Linux\":\n  Sanitizers: [address]\n", named: "QA")
        #expect(releaseSan.buildWarnings.contains { $0.contains("Sanitizers is enabled on a release build") })

        #expect(error { () throws(BundlerError) in
            try parse(baseYAML + "\n\"Bad: Mac\":\n  Sanitizers: [address, thread]\n", named: "Bad")
        }?.contains("both address and thread") == true)

        #expect(error { () throws(BundlerError) in
            try parse(baseYAML + "\n\"Bad: Windows\":\n  Sanitizers: [thread]\n", named: "Bad")
        }?.contains("isn't supported on Windows") == true)

        #expect(error { () throws(BundlerError) in
            try parse(baseYAML + """
            
            "Bad: Mac":
              Sanitizers: [address]
              MacOSAppBundle:
                Distribution: DeveloperID
                Signature:
                  Identity: "Developer ID Application: Example (ABCDE12345)"
            """, named: "Bad")
        }?.contains("Distribution: DeveloperID") == true)
    }

    // MARK: Platform building blocks & inheritance

    @Test func `Base can declare MacOSBuilding, LinuxBuilding and WindowsBuilding without clashing`() throws {
        let yaml = """
        Base:
          AppID: org.example.app
          Name: Example
          Version: "1.2.3"
          SwiftFlags: [-warnings-as-errors]
          MacOSBuilding:
            LinkerFlags: [-no_compact_unwind]
          LinuxBuilding:
            Linker: lld
            AsNeeded: false
            Hardening: false
            LinkerFlags: [--build-id]
          WindowsBuilding:
            ICF: true
            Hardening: false
            StackSize: 8388608
            LinkerFlags: [/INCREMENTAL:NO]
        "Mac: Base":
          MacOSAppBundle: {}
        "Linux: Base":
          LinuxElfFolder: {}
        "Windows: Base":
          WindowsExeFolder: {}
        """
        let (mac, macSchemaWarnings) = try parse(yaml, named: "Mac")
        #expect(macSchemaWarnings.isEmpty)
        #expect(mac.buildWarnings.isEmpty)
        let macArgs = mac.buildArguments(packageDirectory: "/Pkg", sourceDirectories: ["Sources"])
        #expect(macArgs.contains("-warnings-as-errors"))
        #expect(macArgs.contains("-no_compact_unwind"))
        #expect(!macArgs.contains("-use-ld=lld"))
        #expect(!macArgs.contains("/OPT:ICF"))

        let (linux, linuxSchemaWarnings) = try parse(yaml, named: "Linux")
        #expect(linuxSchemaWarnings.isEmpty)
        #expect(linux.requiredBuildTools == [.lld])
        let linuxArgs = linux.buildArguments(packageDirectory: "/Pkg", sourceDirectories: ["Sources"])
        #expect(linuxArgs.contains("-warnings-as-errors"))
        #expect(linuxArgs.contains("-use-ld=lld"))
        #expect(linuxArgs.contains("-fuse-ld=lld"))
        #expect(linuxArgs.contains("--build-id"))
        #expect(!linuxArgs.contains("--as-needed"))
        #expect(!linuxArgs.contains("relro"))

        let (windows, winSchemaWarnings) = try parse(yaml, named: "Windows")
        #expect(winSchemaWarnings.isEmpty)
        #expect(windows.buildWarnings.isEmpty)
        let winArgs = windows.buildArguments(packageDirectory: "C:/Pkg", sourceDirectories: ["Sources"])
        #expect(winArgs.contains("-warnings-as-errors"))
        #expect(winArgs.contains("/OPT:REF"))
        #expect(winArgs.contains("/OPT:ICF"))
        #expect(winArgs.contains("/STACK:8388608"))
        #expect(winArgs.contains("/INCREMENTAL:NO"))
        #expect(!winArgs.contains("/DYNAMICBASE"))
    }

    @Test func `WindowsBuilding validates ICF with DeadStrip and StackSize bounds`() throws {
        #expect(error { () throws(BundlerError) in
            try parse(baseYAML + """
            
            "Bad: Windows":
              DeadStrip: false
              WindowsBuilding:
                ICF: true
            """, named: "Bad")
        }?.contains("WindowsBuilding.ICF requires dead-code stripping") == true)

        #expect(error { () throws(BundlerError) in
            try parse(baseYAML + """
            
            "Bad: Windows":
              WindowsBuilding:
                StackSize: 1024
            """, named: "Bad")
        }?.contains("less than 65536") == true)

        let (unaligned, _) = try parse(baseYAML + """
        
        "Odd: Windows":
          WindowsBuilding:
            StackSize: 70000
        """, named: "Odd")
        #expect(unaligned.buildWarnings.contains { $0.contains("4096-byte page size") })
    }

    // MARK: Pass-through flag hygiene

    @Test func `Pass-through flags reject repeated wrappers and warn on common pitfalls`() throws {
        #expect(error { () throws(BundlerError) in
            try parse(baseYAML + "\n\"Bad: Mac\":\n  SwiftFlags: [-Xswiftc, -Osize]\n", named: "Bad")
        }?.contains("shouldn't contain -Xswiftc") == true)

        #expect(error { () throws(BundlerError) in
            try parse(baseYAML + "\n\"Bad: Mac\":\n  LinkerFlags: [-Xlinker, -dead_strip]\n", named: "Bad")
        }?.contains("shouldn't contain -Xlinker") == true)

        #expect(error { () throws(BundlerError) in
            try parse(baseYAML + "\n\"Bad: Mac\":\n  CFlags: [\"\"]\n", named: "Bad")
        }?.contains("empty flag") == true)

        let (macPitfalls, _) = try parse(baseYAML + """
        
        "Warn: Mac":
          Optimization: size
          SwiftFlags: ["-O", "-target", "-foo -bar"]
        """, named: "Warn")
        #expect(macPitfalls.buildWarnings.contains { $0.contains("more than one flag in one string") })
        #expect(macPitfalls.buildWarnings.contains { $0.contains("overriding Optimization") })
        #expect(macPitfalls.buildWarnings.contains { $0.contains("conflicts with MacOSAppBundle.Architectures") })

        let (linuxPitfall, _) = try parse(baseYAML + """
        
        "Warn: Linux":
          LinuxBuilding:
            SwiftFlags: [-no-toolchain-stdlib-rpath]
        """, named: "Warn")
        #expect(linuxPitfall.buildWarnings.contains { $0.contains("macro plugins") })

        let (winPitfall, _) = try parse(baseYAML + """
        
        "Warn: Windows":
          WindowsBuilding:
            LinkerFlags: ["/SUBSYSTEM:WINDOWS"]
        """, named: "Warn")
        #expect(winPitfall.buildWarnings.contains { $0.contains("WindowsExeFolder.Console") })
    }

    // MARK: MinimumSystemVersion validation

    @Test func `MinimumSystemVersion must be numeric and no older than Package.swift's macOS platform`() throws {
        #expect(MacOSAppBundle.isValidVersion("12"))
        #expect(MacOSAppBundle.isValidVersion("13.0"))
        #expect(MacOSAppBundle.isValidVersion("14.2.1"))
        #expect(!MacOSAppBundle.isValidVersion(""))
        #expect(!MacOSAppBundle.isValidVersion("Sonoma"))
        #expect(!MacOSAppBundle.isValidVersion("13."))
        #expect(!MacOSAppBundle.isValidVersion("v13.0"))

        #expect(MacOSAppBundle.compareVersions("14", "14.0") == .orderedSame)
        #expect(MacOSAppBundle.compareVersions("12.0", "14.0") == .orderedAscending)
        #expect(MacOSAppBundle.compareVersions("14.2", "14.0") == .orderedDescending)

        #expect(error { () throws(BundlerError) in
            try parse(baseYAML + "\n\"Bad: Mac\":\n  MacOSAppBundle:\n    MinimumSystemVersion: Sonoma\n", named: "Bad")
        }?.contains("isn't a macOS version") == true)

        let (olderProfile, _) = try parse(baseYAML + """
        
        "Older: Mac":
          MacOSAppBundle:
            MinimumSystemVersion: "12.0"
        """, named: "Older")
        guard case let .macOSAppBundle(olderOptions) = olderProfile.format else {
            Issue.record("expected MacOSAppBundle")
            return
        }
        let format = MacOSAppBundle(profile: olderProfile, options: olderOptions, configurationDirectory: "/Pkg")
        let product = PackageGraph.Product(name: "App", isExecutable: true, targets: ["App"])
        let package14 = PackageGraph(
            name: "Pkg",
            minimumMacOSVersion: "14.0",
            products: [product],
            targets: [PackageGraph.Target(
                name: "App",
                targetDependencies: [],
                productDependencies: [],
                path: "Sources/App"
            )],
            dependencies: []
        )
        #expect(error { () throws(BundlerError) in
            try format.checkPackage(package14, product: product)
        }?.contains("older than Package.swift's macOS platform (14.0)") == true)

        let package12 = PackageGraph(
            name: "Pkg",
            minimumMacOSVersion: "12.0",
            products: [product],
            targets: [PackageGraph.Target(
                name: "App",
                targetDependencies: [],
                productDependencies: [],
                path: "Sources/App"
            )],
            dependencies: []
        )
        try format.checkPackage(package12, product: product)
    }

    // MARK: Cassette constructor safety check

    @Test func `CassetteBuildCheck warns on cassette C files lacking used when dead-stripping or LTO is active`(
    ) throws {
        let root = try FileSystem.temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let targetDir = root.appendingPathComponents(["Sources", "WebCassette"])
        try FileSystem.createDirectory(targetDir)
        let cFile = targetDir.appendingPathComponent("Main.cassette.c")

        let product = PackageGraph.Product(name: "App", isExecutable: true, targets: ["App"])
        let package = PackageGraph(
            name: "Pkg",
            minimumMacOSVersion: "12.0",
            products: [product],
            targets: [
                PackageGraph.Target(
                    name: "App",
                    targetDependencies: ["WebCassette"],
                    productDependencies: [PackageGraph.ProductReference(name: "Cassette", package: "SwiftDuet")],
                    path: "Sources/App"
                ),
                PackageGraph.Target(
                    name: "WebCassette",
                    targetDependencies: [],
                    productDependencies: [],
                    path: "Sources/WebCassette"
                ),
            ],
            dependencies: [
                PackageGraph.Dependency(
                    identity: "swiftduet",
                    name: "SwiftDuet",
                    path: "/SD",
                    traits: [],
                    dependencies: []
                ),
            ]
        )
        let (releaseProfile, _) = try parse(baseYAML, named: "Mac")
        let (debugProfile, _) = try parse(baseYAML + "\n\"D: Mac\":\n  Configuration: debug\n", named: "D")

        // Outdated cassette C file without `used` triggers a warning under release dead-stripping.
        try FileSystem.write(
            Data("""
            __attribute__((constructor)) static void register_cassette(void) {
                swiftduet_cassette_register_v1(&node);
            }
            """.utf8),
            to: cFile
        )
        let releaseWarnings = CassetteBuildCheck.warnings(
            package: package,
            product: product,
            packageDirectory: root,
            profile: releaseProfile
        )
        #expect(releaseWarnings.count == 1)
        #expect(releaseWarnings[0].contains("Sources/WebCassette/Main.cassette.c"))
        #expect(releaseWarnings[0].contains("__attribute__((constructor, used))"))

        // Debug builds without dead-stripping or LTO don't warn.
        #expect(CassetteBuildCheck.warnings(
            package: package,
            product: product,
            packageDirectory: root,
            profile: debugProfile
        ).isEmpty)

        // Updated cassette C file with `used` produces no warnings.
        try FileSystem.write(
            Data("""
            __attribute__((constructor, used)) static void register_cassette(void) {
                swiftduet_cassette_register_v1(&node);
            }
            """.utf8),
            to: cFile
        )
        #expect(CassetteBuildCheck.warnings(
            package: package,
            product: product,
            packageDirectory: root,
            profile: releaseProfile
        ).isEmpty)
    }

    // MARK: Root source directories

    @Test func `PackageGraph collects distinct top-level source directories excluding build directories`() {
        let product = PackageGraph.Product(name: "App", isExecutable: true, targets: ["App"])
        let package = PackageGraph(
            name: "Pkg",
            minimumMacOSVersion: nil,
            products: [product],
            targets: [
                PackageGraph.Target(
                    name: "App",
                    targetDependencies: ["Shared", "Ignored"],
                    productDependencies: [],
                    path: "Sources/App"
                ),
                PackageGraph.Target(
                    name: "Shared",
                    targetDependencies: [],
                    productDependencies: [],
                    path: "CustomSources/Shared"
                ),
                PackageGraph.Target(
                    name: "Ignored",
                    targetDependencies: [],
                    productDependencies: [],
                    path: ".bundlerBuild/Gen"
                ),
            ],
            dependencies: []
        )
        #expect(package.rootSourceDirectories(for: product) == ["CustomSources", "Sources"])
    }
}
