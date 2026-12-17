import Foundation
import PathWorks
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif os(Windows)
    import WinSDK
#endif

/// Target language emitted by the code generator.
package enum OutputLanguage: String, CaseIterable, Sendable {
    /// TypeScript source (`.ts`).
    case typeScript = "ts"
    /// JavaScript modules with JSDoc type annotations (`.js`).
    case javaScript = "js"

    /// File extension for this output language.
    package var fileExtension: String {
        rawValue
    }
}

// MARK: - Paths

/// Path utilities for canonical paths, output path resolution, and input file discovery.
///
/// String-level path manipulation (components, `.` / `..`, extensions) is delegated to `PathWorks`; only symlink
/// resolution inspects the filesystem.
///
/// Canonical internal paths use leading `/` and `/` separators on every platform. On Windows, the first component is
/// the drive letter (e.g. `/C:/Users`) or UNC server share (e.g. `/\\server/share`). ``text(_:)`` and ``system(_:)``
/// convert between normalised internal form and native system paths.
enum Paths {
    // MARK: The system's paths

    /// Normalises a platform or user-supplied path string.
    ///
    /// Outside Windows, returns `path` unchanged. On Windows, backslashes become `/`, relative paths remain relative,
    /// and drive-relative paths such as `\Users` begin with `/`.
    static func text(_ path: String) -> String {
        #if os(Windows)
            let path = path.replacing("\\", with: "/")
            // A server: `//server/share`.
            if path.hasPrefix("//") {
                return #"/\\"# + path.drop { $0 == "/" }
            }
            // A drive, which Foundation writes both with a slash before it and without it.
            let rest = path.hasPrefix("/") ? path.dropFirst() : path[...]
            guard let letter = rest.first, letter.isASCII, letter.isLetter, rest.dropFirst().first == ":",
                  rest.count == 2 || rest.dropFirst(2).first == "/" else {
                return path
            }
            return "/" + letter.uppercased() + rest.dropFirst()
        #else
            return path
        #endif
    }

    /// Normalised path string for a file URL.
    static func text(of url: URL) -> String {
        text(url.path)
    }

    /// Converts a normalised absolute path back into a native system path.
    static func system(_ text: String) -> String {
        #if os(Windows)
            if text.hasPrefix(#"/\\"#) {
                return String(text.dropFirst()).replacing("/", with: "\\")
            }
            let path = volume(of: text) == nil ? text : String(text.dropFirst())
            // `C:` alone is the current directory of the drive.
            return path.hasSuffix(":") ? path + "/" : path
        #else
            return text
        #endif
    }

    /// File URL corresponding to a normalised absolute path.
    static func url(_ text: String) -> URL {
        URL(fileURLWithPath: system(text))
    }

    #if os(Windows)
        /// Leading drive letter or UNC server share in a normalised path, or `nil` if absent.
        private static func volume(of text: String) -> String? {
            guard text.hasPrefix("/"), let first = text.split(separator: "/").first,
                  first.hasPrefix(#"\\"#) || (first.count == 2 && first.last == ":") else {
                return nil
            }
            return String(first)
        }
    #endif

    /// Resolves `path` (treated as relative even if it begins with `/`) against normalised `base`, clamping `..` to the
    /// filesystem or drive/UNC root.
    private static func append(_ path: String, to base: String) -> String {
        #if os(Windows)
            guard let volume = volume(of: base) else {
                return base.appendingPathComponent(path)
            }
            let joined = Array(base.pathComponents.dropFirst()).rootPath.appendingPathComponent(path)
            return "/" + volume + (joined == "/" ? "" : joined)
        #else
            return base.appendingPathComponent(path)
        #endif
    }

    // MARK: Real paths

    /// Resolves symlinks for an existing file or directory, returning `nil` if it does not exist.
    static func realPath(_ path: String) -> String? {
        #if os(Windows)
            finalPath(path)
        #else
            guard let resolved = realpath(path, nil) else {
                return nil
            }
            defer { free(resolved) }
            return String(cString: resolved)
        #endif
    }

    #if os(Windows)
        /// Resolves the canonical path for an existing file or directory via Win32 with symlinks expanded.
        private static func finalPath(_ text: String) -> String? {
            // This form of a path has no limit of length.
            let native = system(text).replacing("/", with: "\\")
            let unlimited = native.hasPrefix(#"\\"#) ? #"\\?\UNC\"# + native.dropFirst(2) : #"\\?\"# + native
            let file = unlimited.withCString(encodedAs: UTF16.self) { path in
                CreateFileW(
                    path,
                    0,
                    DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                    nil,
                    DWORD(OPEN_EXISTING),
                    // Opens directories too.
                    DWORD(FILE_FLAG_BACKUP_SEMANTICS),
                    nil
                )
            }
            guard let file, file != INVALID_HANDLE_VALUE else {
                return nil
            }
            defer { CloseHandle(file) }
            let capacity = GetFinalPathNameByHandleW(file, nil, 0, DWORD(VOLUME_NAME_DOS))
            var buffer = [WCHAR](repeating: 0, count: Int(capacity))
            let length = GetFinalPathNameByHandleW(file, &buffer, capacity, DWORD(VOLUME_NAME_DOS))
            guard length > 0, length < capacity else {
                return nil
            }
            let final = String(decoding: buffer.prefix(Int(length)), as: UTF16.self)
            if final.hasPrefix(#"\\?\UNC\"#) {
                return Self.text(#"\\"# + final.dropFirst(8))
            }
            return Self.text(final.hasPrefix(#"\\?\"#) ? String(final.dropFirst(4)) : final)
        }
    #endif

    /// Resolves `path` against `directory` if relative and lexically normalises `.` and `..` segments.
    static func absolute(_ path: String, from directory: URL) -> String {
        let path = text(path)
        let directory = text(of: directory)
        guard path.hasPrefix("/") else {
            return append(path, to: directory.pathComponents.rootPath)
        }
        #if os(Windows)
            if let volume = volume(of: path) {
                return append(String(path.dropFirst(1 + volume.count)), to: "/" + volume)
            }
            // Without a drive, it's on the directory's.
            return append(path, to: volume(of: directory).map { "/" + $0 } ?? "/")
        #else
            return path.pathComponents.rootPath
        #endif
    }

    /// Canonicalises `url` by resolving symlinks along its longest existing path prefix so equivalent paths compare
    /// equal even before the leaf file exists.
    static func canonical(_ url: URL) -> URL {
        let path = text(of: url).pathComponents.rootPath
        for prefix in path.intermediaryPaths.reversed() {
            if let real = realPath(prefix) {
                let rest = Array(path.pathComponents.dropFirst(prefix.pathComponents.count))
                return Self.url(real.appendingPathComponents(rest))
            }
        }
        return Self.url(path)
    }

    /// Computes the output file URL for an `@Exposed(path)` declaration.
    ///
    /// Leading `/` resolves relative to `emitRoot`; other paths resolve relative to the directory containing `file`.
    /// When
    /// `outputDirectory` is given, only the file name component is preserved. In all cases the extension is replaced
    /// (or appended) for `language`.
    ///
    /// - Parameters:
    ///   - path: Path specified in `@Exposed`.
    ///   - file: Canonical path of the declaring Swift file.
    ///   - emitRoot: Base directory for paths starting with `/`.
    ///   - outputDirectory: Optional flat output directory overriding directory components, or `nil`.
    ///   - language: Target output language.
    /// - Returns: Canonical output file URL.
    static func output(
        for path: String,
        declaredIn file: URL,
        emitRoot: URL,
        outputDirectory: URL? = nil,
        language: OutputLanguage
    ) -> URL {
        let base = path.hasPrefix("/") ? text(of: emitRoot) : text(of: file).removingLastPathComponent
        let joined = append(path, to: base)
        let renamed = fileName(for: path, language: language)
        let directory = outputDirectory.map { text(of: $0) } ?? joined.removingLastPathComponent
        return canonical(url(directory.appendingPathComponent(renamed)))
    }

    /// Output file name for `@Exposed(path)` with `language`'s extension.
    static func fileName(for path: String, language: OutputLanguage) -> String {
        let name = path.lastPathComponent ?? ""
        return name.separateExtension.base + "." + language.fileExtension
    }

    /// Returns `target` relative to `directory` (such as `../Sources/Windows.swift`), or the full native path on
    /// Windows if they live on different drives.
    static func relative(_ target: URL, from directory: URL) -> String {
        let target = text(of: target)
        let directory = text(of: directory)
        #if os(Windows)
            guard target.pathComponents.first == directory.pathComponents.first else {
                return system(target)
            }
        #endif
        return target.relative(to: directory)
    }
}

// MARK: - SourceCollector

/// Discovers Swift source files from generator input paths.
enum SourceCollector {
    /// Discovered Swift files and watched paths derived from generator inputs.
    struct Collection: Equatable {
        /// Canonical file URLs of discovered Swift files in deterministic order, deduplicated.
        var files: [URL] = []
        /// Normalised canonical paths of all traversed directories, including symlink targets.
        var directories: [String] = []
        /// Normalised canonical paths of files passed explicitly as inputs.
        var explicitFiles: [String] = []
        /// Normalised paths of traversed symlinks (each using its link path inside its canonical parent directory).
        var symbolicLinks: [String] = []
    }

    /// Collects deduplicated canonical Swift file URLs from `inputs`.
    ///
    /// Explicit file inputs are included directly. Directories are traversed recursively, following symlinks and
    /// skipping dot-prefixed entries (such as `.build` and `.git`). Each real file and directory is visited once
    /// regardless of symlink aliases.
    ///
    /// - Parameters:
    ///   - inputs: File and directory paths passed to the generator.
    ///   - currentDirectory: Working directory used to resolve relative inputs.
    ///   - diagnostics: Appends an error diagnostic for each missing input path.
    /// - Returns: Discovered Swift file URLs in stable order.
    static func collect(
        _ inputs: [String],
        currentDirectory: URL,
        diagnostics: inout [GeneratorDiagnostic]
    ) -> [URL] {
        collection(of: inputs, currentDirectory: currentDirectory, diagnostics: &diagnostics).files
    }

    /// Discovers Swift files in `inputs` along with traversed directories and explicit input files, following the rules
    /// of ``collect(_:currentDirectory:diagnostics:)``.
    static func collection(
        of inputs: [String],
        currentDirectory: URL,
        diagnostics: inout [GeneratorDiagnostic]
    ) -> Collection {
        var collection = Collection()
        var seenFiles: Set<String> = []
        var seenDirectories: Set<String> = []

        /// Records a file URL if not already seen.
        func add(_ path: String) {
            if seenFiles.insert(path).inserted {
                collection.files.append(Paths.url(path))
            }
        }

        /// Recursively scans a directory by canonical path for `.swift` files.
        func walk(_ directory: String) {
            guard seenDirectories.insert(directory).inserted else {
                return
            }
            collection.directories.append(directory)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: Paths.system(directory)) else {
                return
            }
            for name in names.sorted() where !name.hasPrefix(".") {
                let path = directory.appendingPathComponent(name)
                guard let real = Paths.realPath(path) else {
                    continue
                }
                // The directory is a real path, so an entry whose real path differs from its own is a symbolic link.
                let isLink = real != path
                if isDirectory(real) {
                    if isLink {
                        collection.symbolicLinks.append(path)
                    }
                    walk(real)
                }
                else if real.lastPathComponent?.separateExtension.ext == "swift" {
                    if isLink {
                        collection.symbolicLinks.append(path)
                    }
                    add(real)
                }
            }
        }

        for input in inputs {
            guard let real = Paths.realPath(Paths.absolute(input, from: currentDirectory)) else {
                diagnostics.append(GeneratorDiagnostic(path: input, message: "no such file or directory"))
                continue
            }
            if isDirectory(real) {
                walk(real)
            }
            else {
                add(real)
                if !collection.explicitFiles.contains(real) {
                    collection.explicitFiles.append(real)
                }
            }
        }
        return collection
    }

    /// Returns whether canonical `path` refers to a directory.
    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: Paths.system(path), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }
}
