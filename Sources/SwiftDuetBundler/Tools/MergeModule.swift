import Foundation
import PathWorks
#if os(Windows)
    import WinSDK
#endif

// MARK: - MergeModule

/// Extracts the files of a Windows Installer merge module (`.msm`), such as that in which Swift's installer keeps the
/// runtime of the architectures other than the PC's.
///
/// A merge module is a Windows Installer database: its `MergeModule.CABinet` stream is a cabinet with the files, named
/// by their keys in the `File` table, which has their real names.
enum MergeModule {
    /// Extracts the files of the module at `path` into `directory`, by their real names.
    ///
    /// - Parameters:
    ///   - path: Absolute path to the merge module.
    ///   - directory: Destination directory, created if missing.
    ///   - temporaryDirectory: Directory for intermediate files.
    /// - Throws: ``BundlerError`` if the module can't be read or expanded, or outside Windows.
    static func extract(
        _ path: String,
        to directory: String,
        temporaryDirectory: String
    ) throws(BundlerError) {
        #if os(Windows)
            let work = temporaryDirectory.appendingPathComponent("MergeModule-\(UUID().uuidString)")
            let expanded = work.appendingPathComponent("Files")
            try FileSystem.createDirectory(expanded)
            defer { try? FileManager.default.removeItem(atPath: work) }

            let cabinet = work.appendingPathComponent("Files.cab")
            let files = try InstallerDatabase(path: path).readModule(cabinet: cabinet)
            let system = Paths.absolute(Toolbox.environmentVariable("SystemRoot") ?? "C:/Windows")
            try Subprocess.run(system.appendingPathComponents(["System32", "expand.exe"]), [
                "-F:*",
                WindowsExeFolder.windowsPath(cabinet),
                WindowsExeFolder.windowsPath(expanded),
            ])
            try FileSystem.createDirectory(directory)
            for file in files {
                try FileSystem.copy(
                    expanded.appendingPathComponent(file.key),
                    to: directory.appendingPathComponent(longName(file.name))
                )
            }
        #else
            throw BundlerError("\(path) can only be read on Windows")
        #endif
    }

    /// The long name of a `FileName` column, which has a short one before it when they differ, as in
    /// `t9eunu0r.dll|swiftCore.dll`.
    static func longName(_ fileName: String) -> String {
        fileName.split(separator: "|").last.map(String.init) ?? fileName
    }
}

#if os(Windows)

    // MARK: - InstallerDatabase

    /// Reads a Windows Installer database with the functions of `msi.dll`, which Swift's `WinSDK` module doesn't
    /// declare.
    private struct InstallerDatabase {
        /// `MSIHANDLE`.
        private typealias Handle = UInt32
        /// `MsiOpenDatabaseW`; its second parameter is a persistence mode instead of a path when it's a small number.
        private typealias OpenDatabase = @convention(c) (UnsafePointer<WCHAR>?, UInt, UnsafeMutablePointer<UInt32>?)
            -> UInt32
        /// `MsiDatabaseOpenViewW`.
        private typealias OpenView = @convention(c) (UInt32, UnsafePointer<WCHAR>?, UnsafeMutablePointer<UInt32>?)
            -> UInt32
        /// `MsiViewExecute`.
        private typealias Execute = @convention(c) (UInt32, UInt32) -> UInt32
        /// `MsiViewFetch`.
        private typealias Fetch = @convention(c) (UInt32, UnsafeMutablePointer<UInt32>?) -> UInt32
        /// `MsiRecordGetStringW`.
        private typealias GetString = @convention(c) (
            UInt32,
            UInt32,
            UnsafeMutablePointer<WCHAR>?,
            UnsafeMutablePointer<DWORD>?
        ) -> UInt32
        /// `MsiRecordReadStream`.
        private typealias ReadStream = @convention(c) (
            UInt32,
            UInt32,
            UnsafeMutablePointer<CChar>?,
            UnsafeMutablePointer<DWORD>?
        ) -> UInt32
        /// `MsiCloseHandle`.
        private typealias Close = @convention(c) (UInt32) -> UInt32

        /// Absolute path to the database.
        let path: String

        /// Writes the module's cabinet to `cabinet`, and returns the key and the name of each of its files.
        ///
        /// - Parameter cabinet: Where to write the cabinet.
        /// - Returns: The rows of the `File` table.
        /// - Throws: ``BundlerError`` if the database can't be opened or read.
        func readModule(cabinet: String) throws(BundlerError) -> [(key: String, name: String)] {
            guard let library = "msi.dll".withCString(encodedAs: UTF16.self, {
                LoadLibraryExW($0, nil, DWORD(LOAD_LIBRARY_SEARCH_SYSTEM32))
            }) else {
                throw BundlerError("\(path) can't be read: msi.dll can't be loaded")
            }
            defer { FreeLibrary(library) }
            let close = try function("MsiCloseHandle", of: library, as: Close.self)
            let open = try function("MsiOpenDatabaseW", of: library, as: OpenDatabase.self)

            var database: Handle = 0
            // 0 is `MSIDBOPEN_READONLY`.
            try check(WindowsExeFolder.windowsPath(path).withCString(encodedAs: UTF16.self) { open($0, 0, &database) })
            defer { _ = close(database) }

            var files: [(key: String, name: String)] = []
            let getString = try function("MsiRecordGetStringW", of: library, as: GetString.self)
            try forEachRecord(of: "SELECT `File`, `FileName` FROM `File`", in: database, library: library) {
                record throws(BundlerError) in
                try files.append((
                    string(1, of: record, with: getString),
                    string(2, of: record, with: getString)
                ))
            }

            var data = Data()
            let readStream = try function("MsiRecordReadStream", of: library, as: ReadStream.self)
            try forEachRecord(
                of: "SELECT `Data` FROM `_Streams` WHERE `Name` = 'MergeModule.CABinet'",
                in: database,
                library: library
            ) { record throws(BundlerError) in
                var buffer = [CChar](repeating: 0, count: 1 << 20)
                var size: DWORD
                repeat {
                    size = DWORD(buffer.count)
                    try check(readStream(record, 1, &buffer, &size))
                    buffer.withUnsafeBytes { data.append(contentsOf: $0.prefix(Int(size))) }
                }
                while size > 0
            }
            guard !files.isEmpty, !data.isEmpty else {
                throw BundlerError("\(path) isn't a merge module with files")
            }
            try FileSystem.write(data, to: cabinet)
            return files
        }

        /// Calls `body` with each record that `query` selects from `database`.
        private func forEachRecord(
            of query: String,
            in database: Handle,
            library: HMODULE,
            _ body: (Handle) throws(BundlerError) -> Void
        ) throws(BundlerError) {
            let close = try function("MsiCloseHandle", of: library, as: Close.self)
            let openView = try function("MsiDatabaseOpenViewW", of: library, as: OpenView.self)
            let execute = try function("MsiViewExecute", of: library, as: Execute.self)
            let fetch = try function("MsiViewFetch", of: library, as: Fetch.self)

            var view: Handle = 0
            try check(query.withCString(encodedAs: UTF16.self) { openView(database, $0, &view) })
            defer { _ = close(view) }
            try check(execute(view, 0))
            while true {
                var record: Handle = 0
                let result = fetch(view, &record)
                if result == UInt32(ERROR_NO_MORE_ITEMS) {
                    return
                }
                try check(result)
                defer { _ = close(record) }
                try body(record)
            }
        }

        /// The text of a record's field, whose numbers start at 1.
        private func string(
            _ field: UInt32,
            of record: Handle,
            with getString: GetString
        ) throws(BundlerError) -> String {
            // The File table's keys have at most 72 characters, and its names, 255.
            var buffer = [WCHAR](repeating: 0, count: 1024)
            var size = DWORD(buffer.count)
            try check(getString(record, field, &buffer, &size))
            return String(decoding: buffer.prefix(Int(size)), as: UTF16.self)
        }

        /// The function of `library` called `name`.
        private func function<Function>(
            _ name: String,
            of library: HMODULE,
            as type: Function.Type
        ) throws(BundlerError) -> Function {
            guard let address = GetProcAddress(library, name) else {
                throw BundlerError("\(path) can't be read: msi.dll has no \(name)")
            }
            return unsafeBitCast(address, to: type)
        }

        /// Throws unless `result` is `ERROR_SUCCESS`.
        private func check(_ result: UInt32) throws(BundlerError) {
            guard result == UInt32(ERROR_SUCCESS) else {
                throw BundlerError("\(path) can't be read as a merge module: error \(result)")
            }
        }
    }
#endif
