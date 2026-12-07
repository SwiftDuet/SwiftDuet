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
    /// The name shown to the user where the platform lists the types, such as "Images".
    public let name: String

    /// The file name extensions of the type, without a dot, such as `png`.
    public let extensions: [String]

    /// Creates a type of file.
    ///
    /// An extension is written without a dot or a wildcard: `png`, not `.png` or `*.png`. Only the last extension of a
    /// file counts, so compressed archives are `gz`, not `tar.gz`. Any other extension is a programming error; in
    /// release builds, it's left out.
    ///
    /// - Parameters:
    ///   - name: The name shown to the user where the platform lists the types.
    ///   - extensions: The file name extensions of the type.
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
