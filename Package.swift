// swift-tools-version: 6.4

import CompilerPluginSupport
import PackageDescription

// MARK: - Settings

let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ApproachableConcurrency"),
]

// MARK: - Platforms

// What depends on the platform the package is built on: the directories of the other platforms, which SwiftDuet leaves
// out; those of their tests, which DesktopTests leaves out; and the targets that SwiftDuet, DesktopTests and the lab
// need there. `Scripts/Hooks/pre-commit` reads `otherPlatforms` and `otherPlatformsTests` from this block, so keep its
// `#if os(Windows)`, `#elseif os(Linux)` and `#else` at the start of their lines.
#if os(Windows)
    let otherPlatforms = ["Platforms/AppKit", "Platforms/AppleWK", "Platforms/GTK", "Platforms/WebKitGTK"]
    let otherPlatformsTests = ["macOS", "Linux"]
    let platformDependencies: [Target.Dependency] = ["WindowsLayer"]
    let labDependencies: [Target.Dependency] = ["LabVideo"]
#elseif os(Linux)
    let otherPlatforms = ["Platforms/AppKit", "Platforms/AppleWK", "Platforms/Win32", "Platforms/WebView2"]
    let otherPlatformsTests = ["macOS", "Windows"]
    let platformDependencies: [Target.Dependency] = ["CGTK"]
    let labDependencies: [Target.Dependency] = ["CGTK"]
#else
    let otherPlatforms = ["Platforms/Win32", "Platforms/WebView2", "Platforms/GTK", "Platforms/WebKitGTK"]
    let otherPlatformsTests = ["Windows", "Linux"]
    let platformDependencies: [Target.Dependency] = []
    let labDependencies: [Target.Dependency] = []
#endif

// swift-log is used where Apple's system log isn't, and only with the WithAppleSwiftLog trait.
let swiftLogCondition: TargetDependencyCondition? = .when(platforms: [.linux, .windows], traits: ["WithAppleSwiftLog"])

// MARK: - Package

let package = Package(
    name: "SwiftDuet",
    platforms: [.macOS(.v12)],
    products: [
        .library(name: "SwiftDuet", targets: ["SwiftDuet"]),
        .library(name: "Cassette", targets: ["Cassette"]),
        .library(name: "CassettePacking", targets: ["CassettePacking"]),
        .library(name: "LoopbackRedirect", targets: ["LoopbackRedirect"]),
        .library(name: "SwiftDuetBundler", targets: ["SwiftDuetBundler"]),
        .library(name: "SwiftDuetTesting", targets: ["SwiftDuetTesting"]),
        .executable(name: "sd-cli", targets: ["sd-cli"]),
        .plugin(name: "SwiftDuetGenPlugin", targets: ["SwiftDuetGenPlugin"]),
        .plugin(name: "SwiftDuetCommand", targets: ["SwiftDuetCommand"]),
        .plugin(name: "SwiftDuetTestPagePlugin", targets: ["SwiftDuetTestPagePlugin"]),
    ],
    traits: [
        .default(enabledTraits: ["WindowsUndocumentedAPIs"]),
        .trait(
            name: "ApplePrivateAPIs",
            description: "Compiles code that uses Apple's private APIs, which the App Store's rules don't allow."
        ),
        .trait(
            name: "WithAppleSwiftLog",
            description: """
            Sends SDLogger's messages to Apple's swift-log on the platforms without Apple's system log, instead of \
            the standard output.
            """
        ),
        .trait(
            name: "WindowsUndocumentedAPIs",
            description: """
            Compiles code that uses functions and messages that Windows doesn't document, such as those of dark menus. \
            Enabled by default.
            """
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/SwiftDuet/lz4.git", from: "1.11001.0"),
        .package(url: "https://github.com/RuiNelson/PathWorks.git", from: "2.1.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.17.2"),
        .package(url: "https://github.com/swiftlang/swift-syntax.git", from: "604.0.0"),
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.3.0"),
    ],
    targets: [
        // MARK: - Framework

        // The rules for reading the `@Exposed` declarations, shared by the macros and the generator.
        .target(
            name: "SwiftDuetSyntax",
            dependencies: [
                .product(name: "SwiftSyntax", package: "swift-syntax"),
            ],
            swiftSettings: swiftSettings
        ),
        .macro(
            name: "SwiftDuetMacros",
            dependencies: [
                "SwiftDuetSyntax",
                .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
                .product(name: "SwiftDiagnostics", package: "swift-syntax"),
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftSyntaxBuilder", package: "swift-syntax"),
                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
            ],
            swiftSettings: swiftSettings
        ),
        // The MIME types of file name extensions, shared by SwiftDuet and the cassette format.
        .target(
            name: "MIMETypes",
            swiftSettings: swiftSettings
        ),
        // The identifiers by which Windows knows an application, shared by SwiftDuet and the bundler.
        .target(
            name: "WindowsIdentity",
            swiftSettings: swiftSettings
        ),
        .target(
            name: "SwiftDuet",
            dependencies: [
                "MIMETypes",
                "SwiftDuetMacros",
                "WindowsIdentity",
                .product(name: "Logging", package: "swift-log", condition: swiftLogCondition),
            ] + platformDependencies,
            exclude: otherPlatforms,
            swiftSettings: swiftSettings
        ),

        // MARK: - Optional modules

        // The optional LoopbackRedirect module: a minimal HTTP server on the loopback address, for the redirect that
        // ends an OAuth login in the browser. It doesn't depend on SwiftDuet.
        .target(
            name: "LoopbackRedirect",
            swiftSettings: swiftSettings
        ),
        // The optional Cassette module, with the cassette format and the registry that the generated C files embed
        // their cassettes in. SwiftDuet doesn't depend on any of them.
        .target(
            name: "CassetteFormat",
            dependencies: [
                .product(name: "LZ4", package: "lz4"),
            ],
            swiftSettings: swiftSettings
        ),
        .target(name: "CassetteRegistry"),
        .target(
            name: "Cassette",
            dependencies: ["CassetteFormat", "CassetteRegistry", "SwiftDuet"],
            swiftSettings: swiftSettings
        ),
        // The optional CassettePacking module, which packs cassettes, for the applications that make them, with the
        // writer and the compressor that it shares with sd-cli. Cassette doesn't depend on them, so an application that
        // only reads cassettes doesn't carry them: the linker can't leave out public code that nothing calls.
        .target(
            name: "CassetteWriting",
            dependencies: [
                "CassetteFormat",
                "MIMETypes",
                .product(name: "LZ4", package: "lz4"),
            ],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "CassettePacking",
            dependencies: ["Cassette", "CassetteFormat", "CassetteWriting"],
            swiftSettings: swiftSettings
        ),

        // MARK: - Testing

        // Headless testing support for @Exposed windows via TestPage. Compiled only in debug builds (the default for
        // `swift test`) so no test support code ships in release builds.
        .target(
            name: "SwiftDuetTesting",
            dependencies: ["SwiftDuet"],
            swiftSettings: swiftSettings
        ),

        // MARK: - Tools

        .target(
            name: "SwiftDuetGenerator",
            dependencies: [
                "SwiftDuetSyntax",
                .product(name: "PathWorks", package: "PathWorks"),
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "SwiftSyntax", package: "swift-syntax"),
            ],
            swiftSettings: swiftSettings
        ),
        // The bundler behind sd-cli bundle, and a product for the tools that read, check or edit Distribute.yaml. It
        // doesn't depend on SwiftDuet.
        .target(
            name: "SwiftDuetBundler",
            dependencies: [
                "WindowsIdentity",
                .product(name: "PathWorks", package: "PathWorks"),
                .product(name: "Yams", package: "Yams"),
            ],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "SwiftDuetVersion",
            swiftSettings: swiftSettings
        ),
        // The implementation of `sd-cli`, kept in a library target so `SwiftDuetCLITests` can test it on every
        // platform without linking an executable entry point.
        .target(
            name: "SwiftDuetCLI",
            dependencies: [
                "CassetteFormat",
                "CassetteWriting",
                "SwiftDuetBundler",
                "SwiftDuetGenerator",
                "SwiftDuetVersion",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            swiftSettings: swiftSettings
        ),
        // sd-cli, SwiftDuet's tool: `generate`, the generator; `cassette`, the cassettes; `bundle`, the bundler.
        .executableTarget(
            name: "sd-cli",
            dependencies: ["SwiftDuetCLI"],
            path: "Sources/SwiftDuetCLIMain",
            swiftSettings: swiftSettings
        ),
        .plugin(
            name: "SwiftDuetGenPlugin",
            capability: .buildTool(),
            dependencies: ["sd-cli"]
        ),
        .plugin(
            name: "SwiftDuetCommand",
            capability: .command(
                intent: .custom(
                    verb: "sd-cli",
                    description: """
                    Runs sd-cli on the package: generate, for the code of the @Exposed windows; cassette, which packs \
                    the cassette targets' directories; bundle, which makes a distributable as a profile says.
                    """
                ),
                permissions: [
                    .writeToPackageDirectory(
                        reason: "sd-cli writes the generated code, the cassettes and the distributables in the package."
                    ),
                ]
            ),
            dependencies: ["sd-cli"]
        ),
        // Generates typed TestPage extensions in a test target for @Exposed windows in the target and its local
        // package dependencies.
        .plugin(
            name: "SwiftDuetTestPagePlugin",
            capability: .buildTool(),
            dependencies: ["sd-cli"]
        ),

        // MARK: - Lab

        // An application in which to try SwiftDuet's features by hand: `swift run Lab`. It isn't a product, so
        // the packages that depend on SwiftDuet don't see it.
        .executableTarget(
            name: "Lab",
            dependencies: ["LoopbackRedirect", "SwiftDuet"] + labDependencies,
            resources: [.process("Web")],
            swiftSettings: swiftSettings,
            plugins: ["SwiftDuetGenPlugin"]
        ),

        // An application with only a status item, whose popover isn't kept loaded, to see how much memory it takes and
        // how long its popover takes to open: `swift run LabStatusItem`. It isn't a product either.
        .executableTarget(
            name: "LabStatusItem",
            dependencies: ["SwiftDuet"],
            resources: [.process("Web")],
            swiftSettings: swiftSettings,
            plugins: ["SwiftDuetGenPlugin"]
        ),

        // MARK: - Tests

        // The tests of every platform that need no graphical session. Those of a single platform are in its own target,
        // MacTests, WindowsTests or LinuxTests, below.
        .testTarget(
            name: "SwiftDuetTests",
            dependencies: [
                "SwiftDuet",
                .product(name: "InMemoryLogging", package: "swift-log", condition: swiftLogCondition),
                .product(name: "Logging", package: "swift-log", condition: swiftLogCondition),
            ],
            swiftSettings: swiftSettings
        ),
        // The tests that need a graphical session, which CI leaves out: those of every platform, and those of this one
        // in its directory. SwiftPM runs each test target in a process of its own, which uses the screen.
        .testTarget(
            name: "DesktopTests",
            dependencies: [
                "SwiftDuet",
                .target(name: "Cassette", condition: .when(platforms: [.macOS, .linux])),
                .target(name: "CassetteWriting", condition: .when(platforms: [.macOS, .linux])),
                .target(name: "SwiftDuetGenerator", condition: .when(platforms: [.macOS])),
            ] + platformDependencies,
            exclude: otherPlatformsTests,
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "CassetteTests",
            dependencies: ["Cassette", "CassetteFormat", "CassettePacking", "CassetteRegistry", "CassetteWriting"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "LoopbackRedirectTests",
            dependencies: ["LoopbackRedirect"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "SwiftDuetBundlerTests",
            dependencies: [
                "SwiftDuetBundler",
                "WindowsIdentity",
                .product(name: "PathWorks", package: "PathWorks"),
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "SwiftDuetCLITests",
            dependencies: [
                "SwiftDuetCLI",
                "SwiftDuetGenerator",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "SwiftDuetGeneratorTests",
            dependencies: ["SwiftDuetGenerator"],
            swiftSettings: swiftSettings
        ),
        // Helper target (not a product) declaring windows imported with @testable import by SwiftDuetTestingTests,
        // mirroring how an application's test target imports its app target.
        .target(
            name: "TestPageWindows",
            dependencies: ["SwiftDuet"],
            path: "Tests/TestPageWindows",
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "SwiftDuetTestingTests",
            dependencies: ["SwiftDuet", "SwiftDuetTesting", "TestPageWindows"],
            swiftSettings: swiftSettings,
            plugins: ["SwiftDuetTestPagePlugin"]
        ),
        .testTarget(
            name: "SwiftDuetMacrosTests",
            dependencies: [
                "SwiftDuetMacros",
                .product(name: "SwiftSyntaxMacrosGenericTestSupport", package: "swift-syntax"),
            ],
            swiftSettings: swiftSettings
        ),
    ]
)

// MARK: - Targets of one platform

#if os(macOS)
    package.targets += [
        // The tests of macOS that need no graphical session.
        .testTarget(
            name: "MacTests",
            dependencies: ["SwiftDuet"],
            swiftSettings: swiftSettings
        ),
    ]
#endif

#if os(Windows)
    package.targets += [
        .target(
            name: "WindowsLayer",
            exclude: ["WebView2/LICENSE.txt", "WebView2/Loader"],
            // SwiftPM tells the trait to Swift by itself, but not to C.
            cSettings: [.define("WindowsUndocumentedAPIs", to: "1", .when(traits: ["WindowsUndocumentedAPIs"]))]
        ),
        // The lab's video player, a control made with Media Foundation, which the lab shows above its page.
        .target(name: "LabVideo"),
        // The tests of Windows that need no graphical session.
        .testTarget(
            name: "WindowsTests",
            dependencies: ["SwiftDuet", "WindowsLayer"],
            swiftSettings: swiftSettings
        ),
    ]
#endif

#if os(Linux)
    package.targets += [
        // GTK 4, with its printers and print jobs, and WebKitGTK, with their C headers, from the system.
        .systemLibrary(
            name: "CGTK",
            pkgConfig: "gtk4 gtk4-unix-print webkitgtk-6.0",
            providers: [.apt(["libgtk-4-dev", "libwebkitgtk-6.0-dev"])]
        ),
        // The tests of Linux that need no graphical session.
        .testTarget(
            name: "LinuxTests",
            dependencies: ["SwiftDuet"],
            swiftSettings: swiftSettings
        ),
    ]
#endif
