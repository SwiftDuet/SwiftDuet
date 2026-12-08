// swift-tools-version: 6.4

import CompilerPluginSupport
import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ApproachableConcurrency"),
]

// The directories of the platforms other than the one the package is built on, those of their tests in DesktopTests,
// and the targets that this one's directories and tests need.
#if os(Windows)
    let otherPlatforms = ["Platforms/AppKit", "Platforms/AppleWK", "Platforms/GTK", "Platforms/WebKitGTK"]
    let otherPlatformsTests = ["macOS", "Linux"]
    let platformDependencies: [Target.Dependency] = ["WindowsLayerBindings"]
#elseif os(Linux)
    let otherPlatforms = ["Platforms/AppKit", "Platforms/AppleWK", "Platforms/Win32", "Platforms/WebView2"]
    let otherPlatformsTests = ["macOS", "Windows"]
    let platformDependencies: [Target.Dependency] = ["CGTK"]
#else
    let otherPlatforms = ["Platforms/Win32", "Platforms/WebView2", "Platforms/GTK", "Platforms/WebKitGTK"]
    let otherPlatformsTests = ["Windows", "Linux"]
    let platformDependencies: [Target.Dependency] = []
#endif

// swift-log is used where Apple's system log isn't, and only with the WithAppleSwiftLog trait.
let swiftLogCondition: TargetDependencyCondition? = .when(platforms: [.linux, .windows], traits: ["WithAppleSwiftLog"])

let package = Package(
    name: "SwiftDuet",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SwiftDuet", targets: ["SwiftDuet"]),
        .library(name: "Cassette", targets: ["Cassette"]),
        .library(name: "LoopbackRedirect", targets: ["LoopbackRedirect"]),
        .executable(name: "sdgen", targets: ["sdgen"]),
        .executable(name: "sdcassette", targets: ["sdcassette"]),
        .executable(name: "sdbundler", targets: ["sdbundler"]),
        .plugin(name: "SwiftDuetGenPlugin", targets: ["SwiftDuetGenPlugin"]),
        .plugin(name: "SwiftDuetGenCommand", targets: ["SwiftDuetGenCommand"]),
        .plugin(name: "CassetteCommand", targets: ["CassetteCommand"]),
        .plugin(name: "SwiftDuetBundlerCommand", targets: ["SwiftDuetBundlerCommand"]),
    ],
    traits: [
        .trait(
            name: "ApplePrivateAPIs",
            description: "Compiles code that uses Apple's private APIs, which the App Store's rules don't allow."
        ),
        .trait(
            name: "WithAppleSwiftLog",
            description: "Sends SDLogger's messages to Apple's swift-log on the platforms without Apple's system log."
        ),
        .default(enabledTraits: ["WithAppleSwiftLog"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", from: "604.0.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
        .package(url: "https://github.com/RuiNelson/PathWorks.git", from: "2.1.0"),
        .package(url: "https://github.com/SwiftDuet/lz4.git", from: "1.11001.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.17.2"),
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.3.0"),
    ],
    targets: [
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
        .target(
            name: "MIMETypes",
            swiftSettings: swiftSettings
        ),
        .target(
            name: "SwiftDuet",
            dependencies: [
                "SwiftDuetMacros",
                "MIMETypes",
                .product(name: "Logging", package: "swift-log", condition: swiftLogCondition),
            ] + platformDependencies,
            exclude: otherPlatforms,
            swiftSettings: swiftSettings
        ),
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
        .target(name: "SwiftDuetVersion", swiftSettings: swiftSettings),
        .executableTarget(
            name: "sdgen",
            dependencies: [
                "SwiftDuetGenerator",
                "SwiftDuetVersion",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            path: "Sources/SwiftDuetGeneratorCLI",
            swiftSettings: swiftSettings
        ),
        .plugin(
            name: "SwiftDuetGenPlugin",
            capability: .buildTool(),
            dependencies: ["sdgen"]
        ),
        .plugin(
            name: "SwiftDuetGenCommand",
            capability: .command(
                intent: .custom(
                    verb: "sdgen",
                    description: "Generates TypeScript or JavaScript for the @Exposed windows of the package."
                ),
                permissions: [
                    .writeToPackageDirectory(reason: "sdgen writes each file where its @Exposed path says."),
                ]
            ),
            dependencies: ["sdgen"]
        ),
        .target(
            name: "CassetteFormat",
            dependencies: [
                "MIMETypes",
                .product(name: "LZ4", package: "lz4"),
            ],
            swiftSettings: swiftSettings
        ),
        .target(name: "CassetteRegistry"),
        // The optional LoopbackRedirect module: a minimal HTTP server on the loopback address, for the redirect that
        // ends an OAuth login in the browser. It doesn't depend on SwiftDuet.
        .target(name: "LoopbackRedirect", swiftSettings: swiftSettings),
        .target(
            name: "Cassette",
            dependencies: ["SwiftDuet", "CassetteFormat", "CassetteRegistry"],
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "sdcassette",
            dependencies: [
                "CassetteFormat",
                "SwiftDuetVersion",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            path: "Sources/CassetteCLI",
            swiftSettings: swiftSettings
        ),
        .plugin(
            name: "CassetteCommand",
            capability: .command(
                intent: .custom(
                    verb: "sdcassette",
                    description: "Packs each directory of the package's cassette targets into a cassette."
                ),
                permissions: [
                    .writeToPackageDirectory(reason: "sdcassette writes each cassette beside its directory."),
                ]
            ),
            dependencies: ["sdcassette"]
        ),
        .target(
            name: "SwiftDuetBundler",
            dependencies: [
                .product(name: "PathWorks", package: "PathWorks"),
                .product(name: "Yams", package: "Yams"),
            ],
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "sdbundler",
            dependencies: [
                "SwiftDuetBundler",
                "SwiftDuetVersion",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            path: "Sources/SwiftDuetBundlerCLI",
            swiftSettings: swiftSettings
        ),
        .plugin(
            name: "SwiftDuetBundlerCommand",
            capability: .command(
                intent: .custom(
                    verb: "sdbundler",
                    description: "Builds a product of the package and makes a distributable of it, as a profile says."
                ),
                permissions: [
                    .writeToPackageDirectory(reason: "sdbundler writes the distributable into the output directory."),
                ]
            ),
            dependencies: ["sdbundler"]
        ),
        // An application in which to try SwiftDuet's features by hand: `swift run SwiftDuetLab`. It isn't a product, so
        // the packages that depend on SwiftDuet don't see it.
        .executableTarget(
            name: "SwiftDuetLab",
            dependencies: ["SwiftDuet", "LoopbackRedirect"],
            resources: [.process("Web")],
            swiftSettings: swiftSettings,
            plugins: ["SwiftDuetGenPlugin"]
        ),
        // The tests of every platform that need no graphical session. Those of a single platform are in its own target,
        // MacTests, WindowsTests or LinuxTests, below.
        .testTarget(
            name: "SwiftDuetTests",
            dependencies: [
                "SwiftDuet",
                .product(name: "Logging", package: "swift-log", condition: swiftLogCondition),
                .product(name: "InMemoryLogging", package: "swift-log", condition: swiftLogCondition),
            ],
            swiftSettings: swiftSettings
        ),
        // The tests that need a graphical session, which CI leaves out: those of every platform, and those of this one
        // in its directory. SwiftPM runs each test target in a process of its own, which uses the screen.
        .testTarget(
            name: "DesktopTests",
            dependencies: [
                "SwiftDuet",
                .target(name: "SwiftDuetGenerator", condition: .when(platforms: [.macOS])),
                .target(name: "Cassette", condition: .when(platforms: [.macOS, .linux])),
                .target(name: "CassetteFormat", condition: .when(platforms: [.macOS, .linux])),
            ] + platformDependencies,
            exclude: otherPlatformsTests,
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "CassetteTests",
            dependencies: ["Cassette", "CassetteFormat", "CassetteRegistry"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "LoopbackRedirectTests",
            dependencies: ["LoopbackRedirect"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "SwiftDuetGeneratorTests",
            dependencies: ["SwiftDuetGenerator"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "SwiftDuetBundlerTests",
            dependencies: [
                "SwiftDuetBundler",
                .product(name: "PathWorks", package: "PathWorks"),
            ],
            swiftSettings: swiftSettings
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
            exclude: ["WebView2/LICENSE.txt", "WebView2/Loader"]
        ),
        .target(
            name: "WindowsLayerBindings",
            dependencies: ["WindowsLayer"],
            swiftSettings: swiftSettings
        ),
        // The tests of Windows that need no graphical session.
        .testTarget(
            name: "WindowsTests",
            dependencies: ["SwiftDuet", "WindowsLayerBindings"],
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
