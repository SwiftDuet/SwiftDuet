import Foundation

// MARK: - PackageGraph

/// Package graph metadata collected from `swift package describe`, `dump-package`, and `show-dependencies`.
public struct PackageGraph: Sendable {
    /// Root package name (used as the prefix for its resource bundles).
    public let name: String
    /// Minimum macOS deployment target declared in `Package.swift` (e.g. `13.0`), or `nil` if omitted.
    public let minimumMacOSVersion: String?
    /// Root package products.
    public let products: [Product]
    /// Root package targets keyed by name.
    public let targets: [String: Target]
    /// Deduplicated direct and transitive package dependencies.
    public let dependencies: [Dependency]

    /// A product of the root package.
    public struct Product: Equatable, Sendable {
        /// Product name.
        public let name: String
        /// Whether this product builds an executable.
        public let isExecutable: Bool
        /// Target names belonging to this product.
        public let targets: [String]
    }

    /// A target of the root package and its dependencies.
    public struct Target: Equatable, Sendable {
        /// Target name.
        public let name: String
        /// Same-package target dependencies.
        public let targetDependencies: [String]
        /// External package product dependencies.
        public let productDependencies: [ProductReference]
        /// Directory relative to the package root (such as `Sources/App`), or `nil` if unknown.
        public var path: String?
    }

    /// A dependency on another package's product as referenced by a target.
    public struct ProductReference: Hashable, Sendable {
        /// Product name.
        public let name: String
        /// Referenced package identity or name, or `nil` if omitted in the manifest.
        public let package: String?
    }

    /// An external package dependency of the root package.
    public struct Dependency: Equatable, Sendable {
        /// Lowercased package identity derived from its URL or path (such as `swiftduet`).
        public let identity: String
        /// Manifest package name (used as the prefix for its resource bundles).
        public let name: String
        /// Local checkout path.
        public let path: String
        /// Enabled package traits.
        public let traits: [String]
        /// Identities of this package's direct dependencies.
        public let dependencies: [String]

        /// Returns whether a manifest package reference matches this dependency by identity or name.
        func matches(_ reference: String) -> Bool {
            reference.lowercased() == identity || reference.lowercased() == name.lowercased()
        }
    }

    /// Creates a package graph explicitly (primarily for testing).
    public init(
        name: String,
        minimumMacOSVersion: String?,
        products: [Product],
        targets: [Target],
        dependencies: [Dependency]
    ) {
        self.name = name
        self.minimumMacOSVersion = minimumMacOSVersion
        self.products = products
        self.targets = Dictionary(targets.map { ($0.name, $0) }) { first, _ in first }
        self.dependencies = dependencies
    }

    /// Queries SwiftPM to construct the package dependency graph.
    ///
    /// - Parameters:
    ///   - directory: Package root directory.
    ///   - swift: Path to the `swift` executable.
    ///   - extraArguments: Additional `swift package` options such as `--scratch-path`.
    ///   - traitArguments: Trait flags passed to `swift package` so `show-dependencies` reflects active traits.
    /// - Returns: Loaded package graph.
    /// - Throws: ``BundlerError`` if any `swift package` command fails or returns invalid JSON.
    static func load(
        directory: String,
        swift: String,
        extraArguments: [String],
        traitArguments: [String]
    ) throws(BundlerError) -> PackageGraph {
        /// Executes a `swift package` subcommand and decodes its JSON output.
        func json<T: Decodable>(_ type: T.Type, _ arguments: [String]) throws(BundlerError) -> T {
            try packageJSON(
                type,
                arguments,
                options: extraArguments + traitArguments,
                directory: directory,
                swift: swift
            )
        }

        let description = try json(DescribeOutput.self, ["describe", "--type", "json"])
        let manifest = try json(DumpPackageOutput.self, ["dump-package"])
        let tree = try json(DependencyNode.self, ["show-dependencies", "--format", "json"])

        let productDependencies = Dictionary(
            manifest.targets.map { target in
                (target.name, target.dependencies.compactMap(\.productReference))
            }
        ) { first, _ in first }
        let targets = description.targets.map { target in
            Target(
                name: target.name,
                targetDependencies: target.targetDependencies ?? [],
                productDependencies: productDependencies[target.name]
                    ?? (target.productDependencies ?? []).map { ProductReference(name: $0, package: nil) },
                path: target.path
            )
        }
        var dependencies: [Dependency] = []
        func collect(_ nodes: [DependencyNode]) {
            for node in nodes where !dependencies.contains(where: { $0.identity == node.identity }) {
                dependencies.append(Dependency(
                    identity: node.identity,
                    name: node.name,
                    path: node.path,
                    traits: node.traits ?? [],
                    dependencies: node.dependencies.map(\.identity)
                ))
                collect(node.dependencies)
            }
        }
        collect(tree.dependencies)

        return .init(
            name: description.name,
            minimumMacOSVersion: description.platforms?.first { $0.name == "macos" }?.version,
            products: description.products.map {
                Product(name: $0.name, isExecutable: $0.type.isExecutable, targets: $0.targets)
            },
            targets: targets,
            dependencies: dependencies
        )
    }

    /// Returns the declared minimum macOS version (such as `13.0`) from `swift package dump-package` without resolving
    /// dependencies.
    ///
    /// - Parameters:
    ///   - directory: Package root directory (e.g. a dependency checkout).
    ///   - swift: Path to the `swift` executable.
    ///   - extraArguments: Additional `swift package` options (such as a custom `--scratch-path` to keep the package
    /// directory clean).
    /// - Returns: Declared minimum macOS version, or `nil` if omitted.
    /// - Throws: ``BundlerError`` if the command fails or returns invalid JSON.
    static func declaredMinimumMacOSVersion(
        ofPackageAt directory: String,
        swift: String,
        extraArguments: [String]
    ) throws(BundlerError) -> String? {
        let manifest = try packageJSON(
            ManifestPlatforms.self,
            ["dump-package"],
            options: extraArguments,
            directory: directory,
            swift: swift
        )
        return manifest.platforms?.first { $0.platformName == "macos" }?.version
    }

    /// Runs a `swift package` command in `directory` and decodes its JSON output as `type`.
    ///
    /// - Parameters:
    ///   - type: Target `Decodable` type.
    ///   - arguments: Subcommand and arguments (such as `["dump-package"]`).
    ///   - options: Global `swift package` options preceding the subcommand (such as `--scratch-path`).
    ///   - directory: Package root directory.
    ///   - swift: Path to the `swift` executable.
    /// - Returns: Decoded JSON payload.
    /// - Throws: ``BundlerError`` if the command fails or decoding fails.
    private static func packageJSON<T: Decodable>(
        _ type: T.Type,
        _ arguments: [String],
        options: [String],
        directory: String,
        swift: String
    ) throws(BundlerError) -> T {
        let output = try Subprocess.run(swift, ["package"] + options + arguments, in: directory)
        // Warnings can come before the JSON.
        let text = output.firstIndex(of: "{").map { output[$0...] } ?? output[...]
        do {
            return try JSONDecoder().decode(type, from: Data(text.utf8))
        }
        catch {
            throw BundlerError(
                "can't read the output of swift package \(arguments.joined(separator: " ")): \(error)"
            )
        }
    }

    // MARK: Products

    /// Resolves the executable product to build.
    ///
    /// - Parameter name: Configured product name, or `nil` to pick the single executable product.
    /// - Returns: Matched executable product.
    /// - Throws: ``BundlerError`` if the product does not exist or selection is ambiguous when `name` is `nil`.
    public func executableProduct(named name: String?) throws(BundlerError) -> Product {
        let executables = products.filter(\.isExecutable)
        let list = executables.map(\.name).joined(separator: ", ")
        if let name {
            guard let product = executables.first(where: { $0.name == name }) else {
                throw BundlerError(
                    "the package \(self.name) has no executable product \(name)"
                        + (executables.isEmpty ? "" : "; its executables are \(list)")
                )
            }
            return product
        }
        guard executables.count == 1, let product = executables.first else {
            if executables.isEmpty {
                throw BundlerError("the package \(self.name) has no executable product")
            }
            throw BundlerError(
                "the package \(self.name) has more than one executable, \(list): choose one with Product"
            )
        }
        return product
    }

    /// All root-package target names transitively required to build `product`.
    public func targetClosure(of product: Product) -> Set<String> {
        var closure: Set<String> = []
        var pending = product.targets
        while let name = pending.popLast() {
            guard closure.insert(name).inserted else {
                continue
            }
            pending += targets[name]?.targetDependencies ?? []
        }
        return closure
    }

    /// External package products referenced directly by targets in `product`.
    public func productDependencies(of product: Product) -> Set<ProductReference> {
        Set(targetClosure(of: product).flatMap { targets[$0]?.productDependencies ?? [] })
    }

    /// Direct and transitive package dependencies reachable from `product`.
    public func dependencyPackages(of product: Product) -> [Dependency] {
        var result: [Dependency] = []
        var pending: [Dependency] = productDependencies(of: product).flatMap { reference in
            dependencies.filter { dependency in
                reference.package.map(dependency.matches) ?? dependency.matches(reference.name)
            }
        }
        while let dependency = pending.popLast() {
            guard !result.contains(dependency) else {
                continue
            }
            result.append(dependency)
            pending += dependencies.filter { dependency.dependencies.contains($0.identity) }
        }
        return result
    }

    /// SwiftDuet dependency package if present in the graph.
    public var swiftDuet: Dependency? {
        dependencies.first { $0.identity == "swiftduet" }
    }

    /// Whether `product` depends on SwiftDuet's `Cassette` or `CassettePacking` product (requiring LZ4 licensing).
    public func usesCassette(_ product: Product) -> Bool {
        uses(["Cassette", "CassettePacking"], in: product)
    }

    /// Whether `product` depends on SwiftDuet's `SwiftDuetBundler` product (requiring the licences of Yams,
    /// LibYAML and PathWorks).
    public func usesBundler(_ product: Product) -> Bool {
        uses(["SwiftDuetBundler"], in: product)
    }

    /// Whether `product` depends on one of SwiftDuet's products `names`.
    private func uses(_ names: [String], in product: Product) -> Bool {
        productDependencies(of: product).contains { reference in
            names.contains(reference.name) && (reference.package.map { swiftDuet?.matches($0) ?? false } ?? true)
        }
    }

    /// Unique sorted top-level relative source directories (such as `["Sources"]`) of root-package targets in
    /// `product`'s target closure, excluding build scratch directories.
    public func rootSourceDirectories(for product: Product) -> [String] {
        var directories: Set<String> = []
        for targetName in targetClosure(of: product) {
            guard let path = targets[targetName]?.path else {
                continue
            }
            let normalised = path.replacingOccurrences(of: "\\", with: "/")
            guard let first = normalised.split(separator: "/").first.map(String.init),
                  !first.isEmpty, first != ".", first != "..",
                  first != ".build", first != ".bundlerBuild" else {
                continue
            }
            directories.insert(first)
        }
        return directories.isEmpty ? ["Sources"] : directories.sorted()
    }

    // MARK: Resource bundles

    /// Filters resource bundle directory names in `binDirectory` to those belonging to `product`.
    ///
    /// Resource bundles are named `<package>_<target>.bundle` (macOS) or `.resources` (other platforms). Filters out
    /// bundles belonging to unrelated targets or products in `binDirectory`.
    ///
    /// - Parameters:
    ///   - names: Directory entries found in the build output directory.
    ///   - product: Target executable product.
    /// - Returns: Matching resource bundle names in original order.
    public func resourceBundles(among names: [String], of product: Product) -> [String] {
        let closure = targetClosure(of: product)
        let packages = dependencyPackages(of: product).map(\.name)
        return names.filter { bundle in
            let base = bundle.hasSuffix(".bundle") ? String(bundle.dropLast(7))
                : bundle.hasSuffix(".resources") ? String(bundle.dropLast(10)) : nil
            guard let base else {
                return false
            }
            if base.hasPrefix(name + "_"), closure.contains(String(base.dropFirst(name.count + 1))) {
                return true
            }
            return packages.contains { base.hasPrefix($0 + "_") }
        }
    }
}

// MARK: - The commands' output

/// JSON output of `swift package describe --type json`.
private struct DescribeOutput: Decodable {
    /// Supported deployment platform.
    struct Platform: Decodable {
        let name: String
        let version: String
    }

    /// Package product.
    struct Product: Decodable {
        let name: String
        let targets: [String]
        let type: ProductType
    }

    /// Single-key dictionary indicating product type (`executable`, `library`, `plugin`, etc.).
    struct ProductType: Decodable {
        /// Whether the key is `executable`.
        let isExecutable: Bool

        /// Inspects the single dictionary key.
        init(from decoder: Decoder) throws {
            isExecutable = try decoder.container(keyedBy: AnyKey.self).allKeys
                .contains { $0.stringValue == "executable" }
        }
    }

    /// Package target.
    struct Target: Decodable {
        let name: String
        let path: String?
        let targetDependencies: [String]?
        let productDependencies: [String]?

        enum CodingKeys: String, CodingKey {
            case name
            case path
            case targetDependencies = "target_dependencies"
            case productDependencies = "product_dependencies"
        }
    }

    let name: String
    let platforms: [Platform]?
    let products: [Product]
    let targets: [Target]
}

/// JSON output of `swift package dump-package`, used to resolve product package origins.
private struct DumpPackageOutput: Decodable {
    /// Manifest target.
    struct Target: Decodable {
        let name: String
        let dependencies: [Dependency]
    }

    /// Manifest target dependency entry (`product`, `byName`, or `target`).
    struct Dependency: Decodable {
        let product: [LooseString]?

        /// Extracted product reference if this entry represents a product dependency.
        var productReference: PackageGraph.ProductReference? {
            guard let product, let name = product.first?.value else {
                return nil
            }
            return PackageGraph.ProductReference(name: name, package: product.dropFirst().first?.value)
        }
    }

    let targets: [Target]
}

/// Platforms decoded from `swift package dump-package`.
private struct ManifestPlatforms: Decodable {
    /// Declared platform minimum version.
    struct Platform: Decodable {
        let platformName: String
        let version: String
    }

    let platforms: [Platform]?
}

/// A node of `swift package show-dependencies --format json`.
private struct DependencyNode: Decodable {
    let identity: String
    let name: String
    let path: String
    let traits: [String]?
    let dependencies: [DependencyNode]
}

/// Decodes a string value, producing `nil` for any non-string JSON value.
private struct LooseString: Decodable {
    /// Decoded string, or `nil` if not a string.
    let value: String?

    /// Decodes a single string if possible, ignoring type mismatches.
    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(String.self)
    }
}

/// Arbitrary string coding key.
private struct AnyKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil

    /// Creates a string key.
    init(stringValue: String) {
        self.stringValue = stringValue
    }

    /// Unused integer key initialiser (always returns `nil`).
    init?(intValue _: Int) {
        nil
    }
}
