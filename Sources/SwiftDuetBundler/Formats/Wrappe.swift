import Foundation
import PathWorks

// MARK: - Wrappe

/// Packs a folder into one executable with [wrappe](https://github.com/Systemcluster/wrappe), for `Packaging: wrappe`
/// on Windows and Linux.
///
/// The executable is wrappe's runner, which unpacks the folder into the user's local application data,
/// `%LOCALAPPDATA%` on Windows and `~/.local/share` on Linux, in a directory named after the application's ID, with
/// one for each version, the first time that version runs; then it runs the folder's executable there, with the current
/// directory it was given. The resource bundles are in the folder, beside the executable, where
/// `Bundle.module` finds them.
enum Wrappe {
    /// Packs a folder.
    ///
    /// - Parameters:
    ///   - folder: The folder's absolute path.
    ///   - command: The executable's name in the folder.
    ///   - packed: The absolute path of the executable to make, which is replaced.
    ///   - appID: The application's ID, which names the directory it unpacks into.
    ///   - buildNumber: The profile's build number, or `nil`.
    ///   - compressionLevel: The level of Zstandard's compression, in ``Packaging/wrappeCompressionLevels``.
    ///   - context: The build, with the tools.
    /// - Throws: ``BundlerError`` if the folder can't be read or wrappe fails.
    static func pack(
        _ folder: String,
        command: String,
        into packed: String,
        appID: String,
        buildNumber: Int?,
        compressionLevel: Int,
        context: AssemblyContext
    ) throws(BundlerError) {
        let versionString = try unpackVersion(
            version: context.version,
            buildNumber: buildNumber,
            digest: FolderDigest.sha256(
                of: folder,
                toolbox: context.toolbox,
                temporaryDirectory: context.temporaryDirectory
            )
        )
        if FileSystem.exists(packed) {
            try FileSystem.remove(packed)
        }
        try Subprocess.run(context.toolbox.path(of: .wrappe), [
            "--unpack-target",
            "local",
            "--unpack-directory",
            appID,
            "--version-string",
            versionString,
            "--console",
            "auto",
            "--current-dir",
            "inherit",
            "--show-information",
            "none",
            "--compression",
            String(compressionLevel),
            folder,
            command,
            packed,
        ])
        context.report(.progress("""
        Packed the folder into \(command) with wrappe, version \(versionString), compression level \(compressionLevel)
        """))
    }

    /// The name of the directory that wrappe unpacks a version into: the version, the build number when there's one,
    /// and the first 8 hexadecimal digits of the folder's digest, so that two builds of the same version unpack apart;
    /// with the characters that a Windows file name can't have as `-`.
    ///
    /// - Parameters:
    ///   - version: The version.
    ///   - buildNumber: The build number, or `nil`.
    ///   - digest: The SHA-256 digest of the folder, in hexadecimal.
    /// - Returns: The name.
    static func unpackVersion(version: AppVersion, buildNumber: Int?, digest: String) -> String {
        let parts = [version.text] + (buildNumber.map { [String($0)] } ?? []) + [String(digest.prefix(8))]
        return .init(parts.joined(separator: "-").map { #"<>:"/\|?*"#.contains($0) ? "-" : $0 })
    }
}
