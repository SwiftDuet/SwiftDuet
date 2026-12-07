import Foundation
import PathWorks
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif os(Windows)
    import WinSDK
#endif

/// The language the generator writes.
package enum OutputLanguage: String, CaseIterable, Sendable {
    /// TypeScript, in `.ts` files.
    case typeScript = "ts"
    /// JavaScript modules with JSDoc types, in `.js` files.
    case javaScript = "js"

    /// The extension of the files written in this language.
    package var fileExtension: String {
        rawValue
    }
}

// MARK: - Paths

/// Path rules: real paths, output paths and the files to read.
///
/// The text of a path (its components, `.` and `..`, its extension) is handled by PathWorks; only finding a real path
/// looks at the disk.
///
/// Absolute paths are texts that start with `/`, with `/` between their components, on every platform. On Windows,
/// whose own paths don't, the drive is the first component, as in `/C:/Users`, or the server is, as in
/// `/\\server/share`. ``text(_:)`` and ``system(_:)`` convert between the two.
enum Paths {
    // MARK: The system's paths

    /// The text of a path that the system, or the user, wrote.
    ///
    /// Outside Windows, it's the path itself. On Windows, where `\` separates components too, a relative path stays
    /// relative, and so does one without a drive, such as `\Users`, whose text starts with `/` all the same.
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

    /// The text of the path of a file URL.
    static func text(of url: URL) -> String {
        text(url.path)
    }

    /// The path that the system takes for the text of an absolute path.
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

    /// The file URL of the text of an absolute path.
    static func url(_ text: String) -> URL {
        URL(fileURLWithPath: system(text))
    }

    #if os(Windows)
        /// The drive or the server that the text of a path starts with, or `nil` if it has none.
        private static func volume(of text: String) -> String? {
            guard text.hasPrefix("/"), let first = text.split(separator: "/").first,
                  first.hasPrefix(#"\\"#) || (first.count == 2 && first.last == ":") else {
                return nil
            }
            return String(first)
        }
    #endif

    /// The text of `path`, which is relative, or is taken as such if it starts with `/`, made absolute against the text
    /// `base`. Its `..` never go beyond the root, which is the drive's, or the server's, on Windows.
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

    /// The text of the real path of an existing file or directory, with every symbolic link resolved, or `nil` if it
    /// doesn't exist.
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
        /// The text of the path that Windows gives an existing file or directory, with every link resolved.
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

    /// The text of `path`, as the user wrote it, made absolute against `directory` when it's relative, with `.` and
    /// `..`
    /// resolved by their text.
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

    /// `url` with the symbolic links of its longest existing part resolved, so that two spellings of the same
    /// path, existing or not, compare equal.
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

    /// The file that `@Exposed(path)` names.
    ///
    /// A path that starts with `/` is relative to `emitRoot`; any other is relative to the directory of the Swift file
    /// that declares the class. With an output directory, only the path's file name counts. Either way, the extension
    /// is replaced with the language's, or added when there is none.
    ///
    /// - Parameters:
    ///   - path: The path written in `@Exposed`.
    ///   - file: The real path of the Swift file.
    ///   - emitRoot: The directory that paths starting with `/` are relative to.
    ///   - outputDirectory: The directory that every file goes to, ignoring the path's directories, or `nil`.
    ///   - language: The language being written.
    /// - Returns: The canonical path of the file to write.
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

    /// The name of the file that `@Exposed(path)` names, with the language's extension.
    static func fileName(for path: String, language: OutputLanguage) -> String {
        let name = path.lastPathComponent ?? ""
        return name.separateExtension.base + "." + language.fileExtension
    }

    /// The path of `target` relative to the directory `directory`, such as `../Sources/Windows.swift`. On Windows, a
    /// path on another drive can't be relative, and is whole.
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

/// Expands the generator's inputs into the Swift files to read.
enum SourceCollector {
    /// What the inputs lead to: the Swift files to read, and what to watch for changes.
    struct Collection: Equatable {
        /// The real paths of the Swift files, each once, in a stable order.
        var files: [URL] = []
        /// The texts of the real paths of every directory visited, including those reached through symbolic links.
        var directories: [String] = []
        /// The texts of the real paths of the files given explicitly, rather than found in a directory.
        var explicitFiles: [String] = []
        /// The texts of the paths of the symbolic links followed in the directories, which aren't real paths: each is a
        /// link's own path, in its real directory.
        var symbolicLinks: [String] = []
    }

    /// The real paths of the Swift files in `inputs`, each once.
    ///
    /// A file given explicitly is always read. A directory is read recursively, following symbolic links, and keeping
    /// only `.swift` files; entries whose names start with `.`, such as `.build` and `.git`, are skipped. Each real
    /// file and directory is visited once, however many links lead to it.
    ///
    /// - Parameters:
    ///   - inputs: The files and directories given to the generator.
    ///   - currentDirectory: The directory that relative inputs are relative to.
    ///   - diagnostics: Where to add an error for each input that doesn't exist.
    /// - Returns: The files, in a stable order.
    static func collect(
        _ inputs: [String],
        currentDirectory: URL,
        diagnostics: inout [GeneratorDiagnostic]
    ) -> [URL] {
        collection(of: inputs, currentDirectory: currentDirectory, diagnostics: &diagnostics).files
    }

    /// The Swift files in `inputs`, with the directories visited to find them and the files given explicitly.
    ///
    /// It follows the rules of ``collect(_:currentDirectory:diagnostics:)``.
    static func collection(
        of inputs: [String],
        currentDirectory: URL,
        diagnostics: inout [GeneratorDiagnostic]
    ) -> Collection {
        var collection = Collection()
        var seenFiles: Set<String> = []
        var seenDirectories: Set<String> = []

        /// Adds a file, unless it was already added.
        func add(_ path: String) {
            if seenFiles.insert(path).inserted {
                collection.files.append(Paths.url(path))
            }
        }

        /// Adds the Swift files under a directory, given by its real path.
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

    /// Whether the real path `path` is a directory.
    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: Paths.system(path), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }
}
