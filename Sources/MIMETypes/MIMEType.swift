#if canImport(UniformTypeIdentifiers)
    import UniformTypeIdentifiers
#endif

/// The MIME types of the files that SwiftDuet's `LocalPage` serves and that `sd-cli cassette` records, so that both
/// give a file the same type.
package enum MIMEType {
    package static let html = "text/html"

    /// The types that WebKit loads, plus the usual files of a web page, so they do not depend on the system's type
    /// database. Each extension appears once: a dictionary literal with a repeated key traps when it is first used.
    private static let known: [String: String] = [
        // Documents
        "html": html,
        "htm": html,
        "shtml": html,
        "xhtml": "application/xhtml+xml",
        "xht": "application/xhtml+xml",
        "xml": "application/xml",
        "xsl": "application/xslt+xml",
        "xslt": "application/xslt+xml",
        "mml": "application/mathml+xml",
        "rss": "application/rss+xml",
        "atom": "application/atom+xml",
        "txt": "text/plain",
        "text": "text/plain",
        "csv": "text/csv",
        "tsv": "text/tab-separated-values",
        "md": "text/markdown",
        "markdown": "text/markdown",
        "ics": "text/calendar",
        "vcf": "text/vcard",
        "vtt": "text/vtt",
        "pdf": "application/pdf",

        // Scripts, styles and data
        "js": "text/javascript",
        "mjs": "text/javascript",
        "cjs": "text/javascript",
        "css": "text/css",
        "json": "application/json",
        "map": "application/json",
        "jsonld": "application/ld+json",
        "webmanifest": "application/manifest+json",
        "wasm": "application/wasm",

        // Images
        "svg": "image/svg+xml",
        "svgz": "image/svg+xml",
        "png": "image/png",
        "apng": "image/apng",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "jpe": "image/jpeg",
        "jfif": "image/jpeg",
        "pjpeg": "image/jpeg",
        "pjp": "image/jpeg",
        "gif": "image/gif",
        "webp": "image/webp",
        "avif": "image/avif",
        "heic": "image/heic",
        "heif": "image/heif",
        "jxl": "image/jxl",
        "jp2": "image/jp2",
        "bmp": "image/bmp",
        "tif": "image/tiff",
        "tiff": "image/tiff",
        "ico": "image/x-icon",
        "cur": "image/x-icon",

        // Fonts
        "woff": "font/woff",
        "woff2": "font/woff2",
        "ttf": "font/ttf",
        "otf": "font/otf",
        "ttc": "font/collection",
        "eot": "application/vnd.ms-fontobject",

        // Audio
        "mp3": "audio/mpeg",
        "mp2": "audio/mpeg",
        "m4a": "audio/mp4",
        "aac": "audio/aac",
        "adts": "audio/aac",
        "wav": "audio/wav",
        "wave": "audio/wav",
        "aif": "audio/aiff",
        "aiff": "audio/aiff",
        "aifc": "audio/aiff",
        "caf": "audio/x-caf",
        "flac": "audio/flac",
        "oga": "audio/ogg",
        "ogg": "audio/ogg",
        "opus": "audio/ogg",
        "weba": "audio/webm",
        "amr": "audio/amr",
        "3gpp": "audio/3gpp",
        "mid": "audio/midi",
        "midi": "audio/midi",

        // Video
        "mp4": "video/mp4",
        "m4v": "video/mp4",
        "mpg": "video/mpeg",
        "mpeg": "video/mpeg",
        "mov": "video/quicktime",
        "qt": "video/quicktime",
        "3gp": "video/3gpp",
        "3g2": "video/3gpp2",
        "webm": "video/webm",
        "mkv": "video/x-matroska",
        "ogv": "video/ogg",

        // Streaming playlists
        "m3u8": "application/vnd.apple.mpegurl",
        "m3u": "audio/mpegurl",
        "mpd": "application/dash+xml",

        // 3D models
        "usdz": "model/vnd.usdz+zip",
        "glb": "model/gltf-binary",
        "gltf": "model/gltf+json",

        // Archives
        "zip": "application/zip",
        "gz": "application/gzip",
        "zst": "application/zstd",
        "7z": "application/x-7z-compressed",
        "bz2": "application/x-bzip2",
        "xz": "application/x-xz",
        "rar": "application/vnd.rar",
    ]

    /// The MIME type for a file name extension.
    ///
    /// The types of the usual files of a web page are SwiftDuet's own, the same on every platform. For another
    /// extension, the system's type database is asked on Apple's platforms when `consultsSystem` is `true`: its answer
    /// depends on the machine, so `sd-cli cassette`, whose cassettes must be the same wherever they're packed, doesn't.
    /// An extension that's still unknown is `application/octet-stream`.
    ///
    /// - Parameters:
    ///   - fileExtension: The extension, without the dot, in any case.
    ///   - consultsSystem: Whether to ask the system's type database about an extension that SwiftDuet doesn't know.
    /// - Returns: The MIME type.
    package static func forExtension(_ fileExtension: String, consultsSystem: Bool = true) -> String {
        let fileExtension = fileExtension.lowercased()
        return known[fileExtension] ?? (consultsSystem ? systemType(forExtension: fileExtension) : nil)
            ?? "application/octet-stream"
    }

    /// The MIME type that the system's type database gives an extension, where there's one.
    private static func systemType(forExtension fileExtension: String) -> String? {
        #if canImport(UniformTypeIdentifiers)
            UTType(filenameExtension: fileExtension)?.preferredMIMEType
        #else
            nil
        #endif
    }

    /// The `Content-Type` header for a MIME type. Text is UTF-8, unless the type has parameters, which are kept.
    package static func contentType(_ type: String) -> String {
        guard !type.contains(";") else {
            return type
        }
        let essence = essence(of: type)
        let isText = essence.hasPrefix("text/") || essence == "application/json" || essence == "application/xml"
            || essence.hasSuffix("+json") || essence.hasSuffix("+xml")
        return isText ? type + "; charset=utf-8" : type
    }

    /// A MIME type without its parameters, spaces or capitals: `text/html` for `Text/HTML; charset=utf-8`.
    package static func essence(of type: String) -> String {
        type.prefix { $0 != ";" }.filter { !$0.isWhitespace }.lowercased()
    }
}
