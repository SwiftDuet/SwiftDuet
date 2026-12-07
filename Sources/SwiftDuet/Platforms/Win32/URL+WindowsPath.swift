import Foundation
import WindowsLayerBindings

// MARK: - URL + Path

extension URL {
    /// The path of a file URL as Windows writes it, such as `C:\Users`.
    var windowsPath: String {
        var path = path(percentEncoded: false)
        // The path of a file URL starts with a slash, before the drive.
        if path.first == "/", path.dropFirst(2).first == ":" {
            path.removeFirst()
        }
        return path.replacing("/", with: "\\")
    }

    /// The file URL with its symbolic links, junctions and mapped drives resolved, as the system has it, for the rules
    /// of the server; the URL as it is if the file or directory doesn't exist.
    ///
    /// Foundation's `resolvingSymlinksInPath()` and `standardizedFileURL` turn a network path, `//server/share`, into
    /// one that doesn't exist, `/server/share`, and a mapped drive leads to one.
    var platformResolvingSymlinksInPath: URL {
        guard let path = FileSystem.finalPath(of: windowsPath) else {
            return self
        }
        return URL(fileURLWithPath: path, isDirectory: hasDirectoryPath)
    }
}
