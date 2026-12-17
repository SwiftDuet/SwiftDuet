import Foundation
import PathWorks

// MARK: - Containers

/// The disk image and the installer package that hold a finished, signed bundle for its distribution.
///
/// ``Bundler`` assembles the bundle in a temporary directory, and the output directory, or the zip of `ZipArchive`,
/// gets the container instead of it:
///
/// ```text
/// Example.app → signed, notarised and stapled → Example.dmg → signed, notarised and stapled → Example.zip
/// Example.app → signed for the App Store → Example.pkg → Example.zip
/// ```
extension MacOSAppBundle {
    /// The file name of the disk image or installer package, or `nil` when the bundle goes in neither.
    var containerFileName: String? {
        options.diskImage?.fileName ?? options.installerPackage?.fileName
    }

    /// Makes the disk image or installer package of `bundle` at `path`.
    ///
    /// - Parameters:
    ///   - bundle: The finished `.app` bundle.
    ///   - path: Where to write the container, in a directory that exists.
    ///   - context: The assembly's tools and report callback.
    /// - Throws: ``BundlerError`` if a tool fails.
    func makeContainer(of bundle: String, at path: String, context: AssemblyContext) throws(BundlerError) {
        if let diskImage = options.diskImage {
            try makeDiskImage(diskImage, of: bundle, at: path, context: context)
        }
        else if let package = options.installerPackage {
            try Subprocess.run(
                context.toolbox.path(of: .productbuild),
                Self.productbuildArguments(bundle: bundle, identity: package.identity, package: path)
            )
            let signed = package.identity.map { ", signed with \($0)" } ?? ", unsigned"
            context.report(.progress("Made the installer package \(package.fileName)\(signed)"))
        }
    }

    /// Stages `bundle` with a link to `/Applications`, makes the image with `diskutil image create from`, and signs,
    /// notarises and staples it as the bundle was.
    private func makeDiskImage(
        _ diskImage: MacOSAppBundleOptions.DiskImage,
        of bundle: String,
        at path: String,
        context: AssemblyContext
    ) throws(BundlerError) {
        let staging = context.temporaryDirectory.appendingPathComponent("DiskImage")
        try FileSystem.createDirectory(staging)
        let name = bundle.lastPathComponent ?? bundle
        // ditto keeps the signature, the stapled ticket and the bundle's symbolic links as they are.
        try Subprocess.run(context.toolbox.path(of: .ditto), [bundle, staging.appendingPathComponent(name)])
        if diskImage.applicationsLink {
            do {
                try FileManager.default.createSymbolicLink(
                    atPath: staging.appendingPathComponent("Applications"),
                    withDestinationPath: "/Applications"
                )
            }
            catch {
                throw BundlerError("the link to /Applications can't be made: \(error.localizedDescription)")
            }
        }
        try Subprocess.run(
            context.toolbox.path(of: .diskutil),
            Self.diskutilArguments(
                volumeName: diskImage.volumeName ?? profile.displayName,
                source: staging,
                image: path
            )
        )
        context.report(.progress("Made the disk image \(diskImage.fileName)"))

        if let signature = options.signature, !signature.isAdHoc {
            var arguments = ["--force", "--sign", signature.identity]
            arguments.append(signature.timestamp ? "--timestamp" : "--timestamp=none")
            try Subprocess.run(context.toolbox.path(of: .codesign), arguments + [path])
            try Subprocess.run(context.toolbox.path(of: .codesign), ["--verify", "--strict", path])
            context.report(.progress("Signed \(diskImage.fileName) with \(signature.identity)"))
        }
        if let notarization = options.notarization {
            try notarize(path, with: notarization, context: context)
        }
    }

    /// `diskutil` arguments that make a compressed, read-only APFS image of `source`'s contents, `ULFO` (lzfse).
    ///
    /// `diskutil image` doesn't replace an image that exists, and `image` is always new: in a directory that the
    /// bundler has just made.
    ///
    /// - Parameters:
    ///   - volumeName: The name the image mounts as.
    ///   - source: The staging directory.
    ///   - image: The image's path.
    /// - Returns: The arguments.
    static func diskutilArguments(volumeName: String, source: String, image: String) -> [String] {
        ["image", "create", "from", "--format", "ULFO", "--volumeName", volumeName, source, image]
    }

    /// `productbuild` arguments that make a package installing `bundle` in `/Applications`, signed with `identity` if
    /// there is one.
    ///
    /// - Parameters:
    ///   - bundle: The `.app` bundle.
    ///   - identity: The installer certificate, or `nil`.
    ///   - package: The package's path.
    /// - Returns: The arguments.
    static func productbuildArguments(bundle: String, identity: String?, package: String) -> [String] {
        ["--component", bundle, "/Applications"] + (identity.map { ["--sign", $0] } ?? []) + [package]
    }
}
