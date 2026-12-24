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

    /// Makes the disk image or installer package of the bundle at `path`.
    ///
    /// - Parameters:
    ///   - distributables: The finished `.app` bundle, alone.
    ///   - path: Where to write the container, in a directory that exists.
    /// - Throws: ``BundlerError`` if a tool fails.
    func makeContainer(of distributables: [AssembledDistributable], at path: String) throws(BundlerError) {
        guard let distributable = distributables.first else {
            return
        }
        let bundle = distributable.path
        let context = distributable.context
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

    /// Stages `bundle` with a link to `/Applications` and the files of `Copy`, makes the image with `diskutil image
    /// create from`, and signs, notarises and staples it as the bundle was.
    private func makeDiskImage(
        _ diskImage: MacOSAppBundleOptions.DiskImage,
        of bundle: String,
        at path: String,
        context: AssemblyContext
    ) throws(BundlerError) {
        let staging = context.temporaryDirectory.appendingPathComponent("DiskImage")
        try FileSystem.createDirectory(staging)
        let name = bundle.fileName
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
        // diskutil leaves .DS_Store out of an image made from a folder, so the Finder's layouts go in afterwards.
        let copies = try diskImageCopies(diskImage)
        let layouts = copies.filter(Self.isFinderLayout)
        try Self.place(copies.filter { !Self.isFinderLayout($0) }, in: staging)
        if !diskImage.copy.isEmpty {
            context.report(.progress("Copied \(diskImage.copy.joined(separator: ", ")) into the disk image"))
        }
        let diskutil = context.toolbox.path(of: .diskutil)
        let volumeName = diskImage.volumeName ?? profile.displayName
        if layouts.isEmpty {
            try Subprocess.run(diskutil, Self.diskutilArguments(volumeName: volumeName, source: staging, image: path))
        }
        else {
            try makeDiskImage(at: path, from: staging, volumeName: volumeName, adding: layouts, context: context)
        }
        context.report(.progress("Made the disk image \(diskImage.fileName)"))

        if let signature = options.signature, !signature.isAdHoc {
            try Subprocess.run(context.toolbox.path(of: .codesign), Self.codesignArguments(signature) + [path])
            try Subprocess.run(context.toolbox.path(of: .codesign), ["--verify", "--strict", path])
            context.report(.progress("Signed \(diskImage.fileName) with \(signature.identity)"))
        }
        if let notarization = options.notarization {
            try notarize(path, with: notarization, context: context)
        }
    }

    /// Makes the image at `path` from `staging` with the Finder's layouts of `layouts` in it, which `diskutil image
    /// create from` leaves out of a folder: a writable sparse bundle first, mounted without showing it in the Finder,
    /// into which they're copied, then converted to the compressed image.
    ///
    /// - Parameters:
    ///   - path: The image's path.
    ///   - staging: The folder of the image's contents.
    ///   - volumeName: The name the image mounts as.
    ///   - layouts: The `.DS_Store` files, with their paths in the image.
    ///   - context: The assembly's tools and report callback.
    /// - Throws: ``BundlerError`` if `diskutil` can't make, mount or convert the image, or a file can't be copied.
    private func makeDiskImage(
        at path: String,
        from staging: String,
        volumeName: String,
        adding layouts: [(destination: String, source: String)],
        context: AssemblyContext
    ) throws(BundlerError) {
        let diskutil = context.toolbox.path(of: .diskutil)
        let writable = context.temporaryDirectory.appendingPathComponent("DiskImage.sparsebundle")
        try Subprocess.run(
            diskutil,
            Self.diskutilArguments(volumeName: volumeName, source: staging, image: writable, format: "UDSB")
        )
        let volume = context.temporaryDirectory.appendingPathComponent("DiskImageVolume")
        try FileSystem.createDirectory(volume)
        try Subprocess.run(
            diskutil,
            ["image", "attach", "--mountOptions", "nobrowse", "--mountPoint", volume, writable]
        )
        var failure: BundlerError?
        do {
            try Self.place(layouts, in: volume)
        }
        catch {
            failure = error
        }
        // Ejected even when a copy failed, so that no volume stays mounted.
        try Subprocess.run(diskutil, ["eject", volume])
        if let failure {
            throw failure
        }
        try Subprocess.run(diskutil, ["image", "create", "from", "--format", "ULFO", writable, path])
        context
            .report(
                .progress(
                    "Put the Finder's layout, \(layouts.map(\.destination).joined(separator: ", ")), in the disk image"
                )
            )
    }

    /// Copies `files` to their places in `folder`, making the directories that they need.
    private static func place(
        _ files: [(destination: String, source: String)],
        in folder: String
    ) throws(BundlerError) {
        for file in files {
            let destination = folder.appendingPathComponent(file.destination)
            try FileSystem.createDirectory(destination.removingLastPathComponent)
            try FileSystem.copy(file.source, to: destination)
        }
    }

    /// Whether a file of `Copy` is a Finder's layout, a `.DS_Store`, which `diskutil` leaves out of an image made from
    /// a folder.
    static func isFinderLayout(_ file: (destination: String, source: String)) -> Bool {
        file.destination.fileName == ".DS_Store"
    }

    /// The files of `DiskImage.Copy`, each with its path in the image: a file under its own name, and a directory's
    /// contents under their paths inside it.
    ///
    /// - Parameter diskImage: The disk image's options.
    /// - Returns: Each file's destination, relative to the image's root, and its absolute source.
    /// - Throws: ``BundlerError`` if a directory can't be read, or two files, or a file and the bundle or the link to
    ///   `/Applications`, would be written to the same place.
    func diskImageCopies(
        _ diskImage: MacOSAppBundleOptions.DiskImage
    ) throws(BundlerError) -> [(destination: String, source: String)] {
        let copied = try Licences.copiedFiles(of: diskImage.copy.map(resolve))
        var occupied = [(destination: profile.displayName + ".app", source: "the bundle")]
        if diskImage.applicationsLink {
            occupied.append((destination: "Applications", source: "the link to /Applications"))
        }
        try Licences.checkNoClash(
            copied,
            occupied: occupied,
            key: "\(profile.name).\(FormatKey.macOSAppBundle.rawValue).DiskImage.Copy"
        )
        return copied
    }

    /// `diskutil` arguments that make an APFS image of `source`'s contents: by default a compressed, read-only one,
    /// `ULFO` (lzfse).
    ///
    /// `diskutil image` doesn't replace an image that exists, and `image` is always new: in a directory that the
    /// bundler has just made.
    ///
    /// - Parameters:
    ///   - volumeName: The name the image mounts as.
    ///   - source: The staging directory.
    ///   - image: The image's path.
    ///   - format: The image's format, such as `UDSB` for a writable sparse bundle.
    /// - Returns: The arguments.
    static func diskutilArguments(
        volumeName: String,
        source: String,
        image: String,
        format: String = "ULFO"
    ) -> [String] {
        ["image", "create", "from", "--format", format, "--volumeName", volumeName, source, image]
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
