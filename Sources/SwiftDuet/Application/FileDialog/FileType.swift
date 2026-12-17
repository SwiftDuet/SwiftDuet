// MARK: - FileType

/// A kind of file that a ``FileDialog`` accepts, identified by its file name extensions.
///
/// Give the types to a dialog with ``FileDialog/types(_:)``:
///
/// ```swift
/// let images = FileType("Images", extensions: ["png", "jpg", "jpeg"])
/// let url = await present(.openFile.types([images]))
/// ```
///
/// The types only guide the user. Check the file itself before trusting what it contains.
public struct FileType: Sendable, Hashable {
    /// The display name shown where the platform lists file types, such as `"Images"`.
    public let name: String

    /// The file name extensions for this type, without a leading dot, such as `png`.
    public let extensions: [String]

    /// Creates a file type.
    ///
    /// Write extensions without a dot or wildcard (`png`, not `.png` or `*.png`). Only the final extension of a file is
    /// matched, so compressed tarballs use `gz` rather than `tar.gz`. Passing any other extension is a programming
    /// error and is omitted in release builds.
    ///
    /// - Parameters:
    ///   - name: The display name shown where the platform lists file types.
    ///   - extensions: The file name extensions for this type.
    public init(_ name: String, extensions: [String]) {
        self.name = name
        self.extensions = extensions.filter { fileExtension in
            let isValid = !fileExtension.isEmpty && !fileExtension.contains { ".*/".contains($0) }
            if !isValid {
                programmingError(
                    "the file type '\(name)' has the extension '\(fileExtension)': write extensions without dots or "
                        + "wildcards, such as 'png'"
                )
            }
            return isValid
        }
    }
}
