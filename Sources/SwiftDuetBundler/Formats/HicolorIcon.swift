// MARK: - HicolorIcon

/// An icon that ``LinuxElfFolder`` installs in hicolor, freedesktop.org's fallback icon theme: the application's, or
/// that of a type of document.
///
/// ```text
/// icons/hicolor/<N>x<N>/<context>/<name>.png
/// icons/hicolor/scalable/<context>/<name>.svg
/// ```
struct HicolorIcon {
    /// What an icon is of, which gives the directory it goes in.
    enum Context: String {
        /// An application.
        case applications = "apps"
        /// A type of document.
        case mimeTypes = "mimetypes"
    }

    /// A file that the profile names, and the key that names it.
    typealias NamedFile = (key: String, path: String)

    /// Sizes in pixels made from the PNG of an `Icon`.
    static let standardSizes = [16, 24, 32, 48, 64, 128, 256, 512]

    /// What the icon is of.
    let context: Context
    /// File name without its extension, by which desktops look for the icon.
    let name: String
    /// SVG installed as the scalable icon, or `nil`.
    var svg: NamedFile?
    /// Paths to the PNGs installed as they are, by size in pixels.
    var pngs: [Int: String] = [:]
    /// The key of ``pngs``, for diagnostics.
    var pngsKey = "PNGIcons"
    /// PNG from which ``madeSizes`` are made, or `nil`.
    var source: NamedFile?
    /// Sizes in pixels to make from ``source``.
    var madeSizes: [Int] = []

    /// The files that must exist before building (``source`` only when sizes are made from it).
    var namedFiles: [NamedFile] {
        var files: [NamedFile] = []
        if let source, !madeSizes.isEmpty {
            files.append(source)
        }
        if let svg {
            files.append(svg)
        }
        for size in pngs.keys.sorted() {
            files.append(("\(pngsKey).\(size)", pngs[size] ?? ""))
        }
        return files
    }
}
