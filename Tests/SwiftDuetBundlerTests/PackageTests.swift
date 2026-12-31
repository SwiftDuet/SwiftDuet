@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing

/// What sd-cli bundle reads of the package: its products, the resource bundles and the licenses they need.
struct PackageTests {
    /// A package `App` with two executables, a library target with resources, and SwiftDuet with its dependencies.
    private let package = PackageGraph(
        name: "App",
        minimumMacOSVersion: "14.0",
        products: [
            PackageGraph.Product(name: "App", isExecutable: true, targets: ["App"]),
            PackageGraph.Product(name: "Tool", isExecutable: true, targets: ["Tool"]),
            PackageGraph.Product(name: "Kit", isExecutable: false, targets: ["Kit"]),
        ],
        targets: [
            PackageGraph.Target(
                name: "App",
                targetDependencies: ["Kit"],
                productDependencies: [
                    PackageGraph.ProductReference(name: "SwiftDuet", package: "SwiftDuet"),
                    PackageGraph.ProductReference(name: "Cassette", package: "SwiftDuet"),
                ]
            ),
            PackageGraph.Target(name: "Kit", targetDependencies: [], productDependencies: []),
            PackageGraph.Target(
                name: "Packer",
                targetDependencies: [],
                productDependencies: [PackageGraph.ProductReference(name: "CassettePacking", package: "SwiftDuet")]
            ),
            PackageGraph.Target(
                name: "Editor",
                targetDependencies: [],
                productDependencies: [PackageGraph.ProductReference(name: "SwiftDuetBundler", package: "SwiftDuet")]
            ),
            PackageGraph.Target(
                name: "Tool",
                targetDependencies: [],
                productDependencies: [PackageGraph.ProductReference(name: "Charts", package: "charts")]
            ),
        ],
        dependencies: [
            PackageGraph.Dependency(
                identity: "swiftduet",
                name: "SwiftDuet",
                path: "/SwiftDuet",
                traits: ["WithAppleSwiftLog"],
                dependencies: ["swift-log"]
            ),
            PackageGraph.Dependency(
                identity: "swift-log",
                name: "swift-log",
                path: "/log",
                traits: [],
                dependencies: []
            ),
            PackageGraph.Dependency(identity: "charts", name: "Charts", path: "/charts", traits: [], dependencies: []),
        ]
    )

    /// The error a closure throws, or `nil`.
    private func error(_ body: () throws(BundlerError) -> some Any) -> String? {
        do {
            _ = try body()
            return nil
        }
        catch {
            return error.message
        }
    }

    @Test func `The product is the one named, or the only executable`() throws {
        #expect(try package.executableProduct(named: "Tool").name == "Tool")
        #expect(error { () throws(BundlerError) in try package.executableProduct(named: nil) }
            == "the package App has more than one executable, App, Tool: choose one with Product")
        #expect(error { () throws(BundlerError) in try package.executableProduct(named: "Kit") }
            == "the package App has no executable product Kit; its executables are App, Tool")
    }

    @Test func `A product's targets and packages include those it depends on`() throws {
        let app = try package.executableProduct(named: "App")
        #expect(package.targetClosure(of: app) == ["App", "Kit"])
        #expect(package.dependencyPackages(of: app).map(\.identity).sorted() == ["swift-log", "swiftduet"])
        #expect(package.usesCassette(app))
        #expect(try !package.usesCassette(package.executableProduct(named: "Tool")))
        #expect(package.usesCassette(PackageGraph.Product(name: "Packer", isExecutable: true, targets: ["Packer"])))
        #expect(!package.usesBundler(app))
        #expect(package.usesBundler(PackageGraph.Product(name: "Editor", isExecutable: true, targets: ["Editor"])))
    }

    @Test func `Only the product's resource bundles are copied`() throws {
        let names = [
            "App_App.bundle",
            "App_Kit.bundle",
            "App_Tool.bundle",
            "Charts_Charts.bundle",
            "SwiftDuet_Web.bundle",
            "App",
            "App_Kit.resources",
            "Other.txt",
        ]
        #expect(try package.resourceBundles(among: names, of: package.executableProduct(named: "App"))
            == ["App_App.bundle", "App_Kit.bundle", "SwiftDuet_Web.bundle", "App_Kit.resources"])
        #expect(try package.resourceBundles(among: names, of: package.executableProduct(named: "Tool"))
            == ["App_Tool.bundle", "Charts_Charts.bundle"])
    }

    @Test func `The licenses follow Licenses/README.md`() {
        #expect(Licences.files(for: .macOS, usesCassette: false, usesSwiftLog: true) == ["SwiftDuet.txt"])
        #expect(Licences.files(for: .macOS, usesCassette: true, usesSwiftLog: false) == ["SwiftDuet.txt", "LZ4.txt"])
        #expect(Licences.files(for: .windows, usesCassette: false, usesSwiftLog: true)
            == ["SwiftDuet.txt", "WebView2.txt", "SwiftLog.txt", "SwiftLogNotice.txt"])
        #expect(Licences.files(for: .linux, usesCassette: true, usesSwiftLog: false) == ["SwiftDuet.txt", "LZ4.txt"])
        #expect(Licences.files(for: .windows, usesCassette: false, usesSwiftLog: false, packsWithWrappe: true)
            == ["SwiftDuet.txt", "WebView2.txt", "Wrappe.txt"])
        #expect(Licences.files(for: .linux, usesCassette: false, usesSwiftLog: false, packsWithWrappe: true)
            == ["SwiftDuet.txt", "Wrappe.txt"])
        #expect(Licences.files(for: .macOS, usesCassette: false, usesSwiftLog: false, packsWithWrappe: true)
            == ["SwiftDuet.txt"])
        #expect(Licences.files(for: .linux, usesCassette: true, usesSwiftLog: false, usesBundler: true)
            == ["SwiftDuet.txt", "LZ4.txt", "LibYAML.txt", "PathWorks.txt", "Yams.txt"])
    }

    @Test func `Every license file named exists in Licenses`() {
        let root = Paths.absolute("../../../Licenses", from: Paths.absolute(#filePath))
        for platform in [Platform.macOS, .windows, .linux] {
            for file in Licences.files(
                for: platform,
                usesCassette: true,
                usesSwiftLog: true,
                usesBundler: true,
                packsWithWrappe: true
            ) {
                let path = root.appendingPathComponents([Licences.directory(for: platform), file])
                #expect(FileManager.default.fileExists(atPath: path), "\(path)")
            }
        }
    }
}
