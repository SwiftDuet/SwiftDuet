import Foundation

// MARK: - PackageGraph

/// What sd-cli bundle needs to know of the package and its dependencies, from `swift package describe`, `dump-package`
/// and `show-dependencies`.
public struct PackageGraph: Sendable {
    /// The root package's name, which prefixes its resource bundles.
    public let name: String
    /// The oldest macOS that the package's manifest declares, such as `13.0`, or `nil` if it declares none.
    public let minimumMacOSVersion: String?
    /// The package's products: their names, whether they're executables, and their targets.
    public let products: [Product]
    /// The package's targets, by name.
    public let targets: [String: Target]
    /// The packages the root depends on, directly or not, each once.
    public let dependencies: [Dependency]

    /// A product of the root package.
    public struct Product: Equatable, Sendable {
        /// Its name.
        public let name: String
        /// Whether it's an executable.
        public let isExecutable: Bool
        /// Its targets.
        public let targets: [String]
    }

    /// A target of the root package, and what it depends on.
    public struct Target: Equatable, Sendable {
        /// Its name.
        public let name: String
        /// The targets of the same package it depends on.
        public let targetDependencies: [String]
        /// The products of other packages it depends on.
        public let productDependencies: [ProductReference]
        /// Its directory, relative to the package's, such as `Sources/App`, or `nil` if it isn't known.
        public var path: String?
    }

    /// A product of another package, as a target names it.
    public struct ProductReference: Hashable, Sendable {
        /// The product's name.
        public let name: String
        /// The package's identity or name, or `nil` if the target names the product alone.
        public let package: String?
    }

    /// A package the root depends on.
    public struct Dependency: Equatable, Sendable {
        /// Its identity, the lowercased last component of its URL or path, such as `swiftduet`.
        public let identity: String
        /// Its name, from its manifest, which prefixes its resource bundles.
        public let name: String
        /// Its checkout.
        public let path: String
        /// Its enabled traits.
        public let traits: [String]
        /// The identities of the packages it depends on.
        public let dependencies: [String]

        /// Whether a target's reference to a package, by identity or name, means this one.
        func matches(_ reference: String) -> Bool {
            reference.lowercased() == identity || reference.lowercased() == name.lowercased()
        }
    }

    /// Creates a graph from its parts, as the tests do.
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

    /// Describes a package with the toolchain.
    ///
    /// - Parameters:
    ///   - directory: The package's directory.
    ///   - swift: The `swift` program.
    ///   - extraArguments: Options for every `swift package` command, such as `--scratch-path`.
    ///   - traitArguments: The options that enable the profile's traits, which `swift package` takes before its
    /// command, so that the dependencies' traits that `show-dependencies` gives follow the root's.
    /// - Returns: The graph.
    /// - Throws: ``BundlerError`` if a command fails or its output can't be read.
    static func load(
        directory: String,
        swift: String,
        extraArguments: [String],
        traitArguments: [String]
    ) throws(BundlerError) -> PackageGraph {
        /// The output of a `swift package` command, with the options of every one.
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

    /// The oldest macOS that a package's manifest declares, such as `13.0`, from `swift package dump-package`.
    ///
    /// Only the manifest is read: the package's dependencies aren't resolved.
    ///
    /// - Parameters:
    ///   - directory: The package's directory, such as a dependency's checkout.
    ///   - swift: The `swift` program.
    ///   - extraArguments: Options for `swift package`, such as a `--scratch-path` of its own, so that nothing is
    /// written in the package's directory.
    /// - Returns: The version, or `nil` if the manifest declares none for macOS.
    /// - Throws: ``BundlerError`` if the command fails or its output can't be read.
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

    /// Runs a `swift package` command in a package's directory, and decodes its JSON output.
    ///
    /// - Parameters:
    ///   - type: What the output is decoded as.
    ///   - arguments: The command and its arguments, such as `dump-package`.
    ///   - options: The options of `swift package` before the command, such as `--scratch-path`.
    ///   - directory: The package's directory.
    ///   - swift: The `swift` program.
    /// - Returns: The decoded output.
    /// - Throws: ``BundlerError`` if the command fails or its output can't be read.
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

    /// The executable product to build.
    ///
    /// - Parameter name: The product the profile names, or `nil` to take the package's only executable.
    /// - Returns: The product.
    /// - Throws: ``BundlerError`` if the product isn't an executable of the package, or the profile names none and the
    /// package doesn't have exactly one.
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

    /// The root package's targets that a product is built from: its own and those they depend on, directly or not.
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

    /// The products of other packages that a product's targets depend on.
    public func productDependencies(of product: Product) -> Set<ProductReference> {
        Set(targetClosure(of: product).flatMap { targets[$0]?.productDependencies ?? [] })
    }

    /// The packages a product depends on, directly or through other packages.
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

    /// The SwiftDuet package, if the root depends on it.
    public var swiftDuet: Dependency? {
        dependencies.first { $0.identity == "swiftduet" }
    }

    /// Whether a product uses SwiftDuet's `Cassette` product, or `CassettePacking`, which depends on it, whose LZ4
    /// brings a licence.
    public func usesCassette(_ product: Product) -> Bool {
        productDependencies(of: product).contains { reference in
            ["Cassette", "CassettePacking"].contains(reference.name)
                && (reference.package.map { swiftDuet?.matches($0) ?? false } ?? true)
        }
    }

    // MARK: Resource bundles

    /// The resource bundles of a product among those in the build's directory.
    ///
    /// A bundle is named `<package>_<target>`, with `.bundle` on macOS and `.resources` elsewhere. It belongs to the
    /// product if its target is one of the product's in the root package, or its package is one the product depends on.
    /// The build's directory can have the bundles of other products, which this leaves out.
    ///
    /// - Parameters:
    ///   - names: The names of the bundles in the build's directory.
    ///   - product: The product.
    /// - Returns: The product's bundles, in the order of `names`.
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

/// The output of `swift package describe --type json`.
private struct DescribeOutput: Decodable {
    /// A platform the package supports.
    struct Platform: Decodable {
        let name: String
        let version: String
    }

    /// A product.
    struct Product: Decodable {
        let name: String
        let targets: [String]
        let type: ProductType
    }

    /// A product's type, a dictionary with one key: `executable`, `library`, `plugin`…
    struct ProductType: Decodable {
        /// Whether the key is `executable`.
        let isExecutable: Bool

        /// Reads the dictionary's key.
        init(from decoder: Decoder) throws {
            isExecutable = try decoder.container(keyedBy: AnyKey.self).allKeys
                .contains { $0.stringValue == "executable" }
        }
    }

    /// A target.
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

/// The output of `swift package dump-package`, for the packages of the products the targets depend on.
private struct DumpPackageOutput: Decodable {
    /// A target.
    struct Target: Decodable {
        let name: String
        let dependencies: [Dependency]
    }

    /// A target's dependency: `{"product": [name, package, aliases, condition]}`, `{"byName": [name, condition]}` or
    /// `{"target": [name, condition]}`.
    struct Dependency: Decodable {
        let product: [LooseString]?

        /// The product, if the dependency is one.
        var productReference: PackageGraph.ProductReference? {
            guard let product, let name = product.first?.value else {
                return nil
            }
            return PackageGraph.ProductReference(name: name, package: product.dropFirst().first?.value)
        }
    }

    let targets: [Target]
}

/// The platforms of the output of `swift package dump-package`.
private struct ManifestPlatforms: Decodable {
    /// A platform the manifest declares.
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

/// A value that's a string, or anything else, read as `nil`.
private struct LooseString: Decodable {
    /// The string, or `nil`.
    let value: String?

    /// Reads the value, if it's a string.
    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(String.self)
    }
}

/// A coding key of any name.
private struct AnyKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil

    /// Creates a key.
    init(stringValue: String) {
        self.stringValue = stringValue
    }

    /// Integer keys aren't used.
    init?(intValue _: Int) {
        nil
    }
}
