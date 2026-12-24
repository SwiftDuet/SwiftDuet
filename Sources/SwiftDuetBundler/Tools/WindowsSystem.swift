import Foundation
import PathWorks
#if os(Windows)
    import WinSDK
#endif

// MARK: - WindowsSDK

/// Locates Windows SDK build tools.
enum WindowsSDK {
    /// Path to the newest installed Windows SDK tool named `program` (such as `rc.exe` or `signtool.exe`) under
    /// `KitsRoot10`, or `nil` on non-Windows hosts or if not found. It's the host architecture's, unless the SDK has
    /// the tool only for x86_64, as earlier ones do some, which Windows on ARM64 runs too.
    ///
    /// - Parameter program: The tool's file name, with `.exe`.
    /// - Returns: Absolute path to the tool, or `nil`.
    static func tool(named program: String) -> String? {
        #if os(Windows)
            guard let root = kitsRoot() else {
                return nil
            }
            let bin = Paths.absolute(root).appendingPathComponent("bin")
            let versions = (try? FileManager.default.contentsOfDirectory(atPath: bin)) ?? []
            let numbered = versions.compactMap { version -> (numbers: [Int], name: String)? in
                let numbers = version.split(separator: ".").compactMap { Int($0) }
                return numbers.isEmpty ? nil : (numbers, version)
            }
            let newestFirst = numbered.sorted { $1.numbers.lexicographicallyPrecedes($0.numbers) }.map(\.name)
            for architecture in [WindowsArchitecture.host, .x86_64] {
                for version in newestFirst {
                    let path = bin.appendingPathComponents([version, architecture.windowsName, program])
                    if FileManager.default.isExecutableFile(atPath: path) {
                        return path
                    }
                }
            }
            return nil
        #else
            return nil
        #endif
    }

    #if os(Windows)
        /// Reads `KitsRoot10` from `HKLM\SOFTWARE\Microsoft\Windows Kits\Installed Roots` across 64-bit and 32-bit
        /// registry views.
        private static func kitsRoot() -> String? {
            let key = #"SOFTWARE\Microsoft\Windows Kits\Installed Roots"#
            for view in [DWORD(0), DWORD(KEY_WOW64_32KEY)] {
                let flags = DWORD(RRF_RT_REG_SZ) | (view == 0 ? 0 : DWORD(RRF_SUBKEY_WOW6432KEY))
                var size: DWORD = 0
                let found = key.withCString(encodedAs: UTF16.self) { subkey in
                    "KitsRoot10".withCString(encodedAs: UTF16.self) { value in
                        RegGetValueW(HKEY_LOCAL_MACHINE, subkey, value, flags, nil, nil, &size)
                    }
                }
                guard found == ERROR_SUCCESS, size > 0 else {
                    continue
                }
                var buffer = [WCHAR](repeating: 0, count: Int(size) / 2 + 1)
                let read = key.withCString(encodedAs: UTF16.self) { subkey in
                    "KitsRoot10".withCString(encodedAs: UTF16.self) { value in
                        RegGetValueW(HKEY_LOCAL_MACHINE, subkey, value, flags, nil, &buffer, &size)
                    }
                }
                if read == ERROR_SUCCESS {
                    return String(decoding: buffer.prefix { $0 != 0 }, as: UTF16.self)
                }
            }
            return nil
        }
    #endif
}

// MARK: - VisualStudio

/// Locates what Visual Studio, or its Build Tools, installs.
enum VisualStudio {
    /// Directory with the Visual C++ runtime's DLLs that applications may distribute, for `architecture`, from the
    /// newest installation that has them, or `nil` if none does or outside Windows.
    ///
    /// - Parameter architecture: The architecture of the DLLs.
    /// - Returns: Absolute path to the directory, such as `…/VC/Redist/MSVC/14.44.35112/x64/Microsoft.VC143.CRT`.
    static func runtimeDirectory(for architecture: WindowsArchitecture) -> String? {
        #if os(Windows)
            // Microsoft documents this path for every version of Visual Studio since 2017.
            let programFiles = Toolbox.environmentVariable("ProgramFiles(x86)") ?? "C:/Program Files (x86)"
            let vswhere = Paths.absolute(programFiles)
                .appendingPathComponents(["Microsoft Visual Studio", "Installer", "vswhere.exe"])
            let arguments = ["-products", "*", "-sort", "-utf8", "-property", "installationPath"]
            guard FileSystem.exists(vswhere), let output = try? Subprocess.run(vswhere, arguments) else {
                return nil
            }
            for line in output.split(whereSeparator: \.isNewline) {
                let visualCPlusPlus = Paths.absolute(line.trimmingWhitespace()).appendingPathComponent("VC")
                if let directory = runtimeDirectory(for: architecture, in: visualCPlusPlus) {
                    return directory
                }
            }
            return nil
        #else
            return nil
        #endif
    }

    /// Directory with the runtime's DLLs for `architecture` in the `VC` directory of an installation, of the version
    /// that it says is its default, or `nil` if it hasn't got them.
    static func runtimeDirectory(for architecture: WindowsArchitecture, in visualCPlusPlus: String) -> String? {
        let versionFile = visualCPlusPlus
            .appendingPathComponents(["Auxiliary", "Build", "Microsoft.VCRedistVersion.default.txt"])
        guard let bytes = try? FileSystem.read(versionFile) else {
            return nil
        }
        let version = String(decoding: bytes, as: UTF8.self).trimmingWhitespace()
        let directory = visualCPlusPlus.appendingPathComponents(["Redist", "MSVC", version, architecture.windowsName])
        let names = (try? FileSystem.contents(of: directory)) ?? []
        return names.first { $0.hasPrefix("Microsoft.VC") && $0.hasSuffix(".CRT") }
            .map(directory.appendingPathComponent)
    }
}

// MARK: - ExecutionAlias

/// Recognises Windows's app execution aliases, such as the `pwsh.exe` of PowerShell 7 installed as a package.
enum ExecutionAlias {
    /// Whether the file at `path` is an app execution alias: an empty file that only starting a process follows, which
    /// `FileManager` takes for one that can't be run. Always `false` outside Windows.
    ///
    /// - Parameter path: Absolute path to the file.
    static func exists(at path: String) -> Bool {
        #if os(Windows)
            var data = WIN32_FIND_DATAW()
            let search = path.replacing("/", with: "\\").withCString(encodedAs: UTF16.self) {
                FindFirstFileW($0, &data)
            }
            guard let search, search != INVALID_HANDLE_VALUE else {
                return false
            }
            FindClose(search)
            // `IO_REPARSE_TAG_APPEXECLINK`, whose macro Swift doesn't import.
            return data.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 && data.dwReserved0 == 0x8000_001B
        #else
            return false
        #endif
    }
}

// MARK: - ExecutableResources

/// Embeds compiled resources into Windows executables via `BeginUpdateResourceW`, `UpdateResourceW`, and
/// `EndUpdateResourceW`.
enum ExecutableResources {
    /// Writes `entries` into `executable`, replacing matching existing type/name/language entries (throws outside
    /// Windows or if Win32 resource updates fail).
    ///
    /// - Parameters:
    ///   - executable: Absolute path to the executable binary.
    ///   - entries: Parsed `.res` resource entries.
    /// - Throws: ``BundlerError`` if modifying resources fails or when invoked off Windows.
    static func update(_ executable: String, with entries: [ResourceFile.Entry]) throws(BundlerError) {
        #if os(Windows)
            let path = executable.replacing("/", with: "\\")
            guard let handle = path.withCString(encodedAs: UTF16.self, { BeginUpdateResourceW($0, false) }) else {
                throw BundlerError("\(executable) can't be changed: \(lastError())")
            }
            for entry in entries {
                var data = entry.data
                let added = withIdentifier(entry.type) { type in
                    withIdentifier(entry.name) { name in
                        data.withUnsafeMutableBytes { bytes in
                            UpdateResourceW(handle, type, name, entry.language, bytes.baseAddress, DWORD(bytes.count))
                        }
                    }
                }
                guard added else {
                    let error = lastError()
                    EndUpdateResourceW(handle, true)
                    throw BundlerError("\(executable) can't take its resources: \(error)")
                }
            }
            guard EndUpdateResourceW(handle, false) else {
                throw BundlerError("\(executable) can't take its resources: \(lastError())")
            }
        #else
            throw BundlerError("\(executable) can only be given resources on Windows")
        #endif
    }

    #if os(Windows)
        /// Passes a resource identifier to `body` either as an integer atom (`MAKEINTRESOURCEW`) or a null-terminated
        /// UTF-16 string.
        private static func withIdentifier<Result>(
            _ identifier: ResourceFile.Identifier,
            _ body: (UnsafePointer<WCHAR>) -> Result
        ) -> Result {
            switch identifier {
            case let .number(number):
                body(UnsafePointer(bitPattern: UInt(number))!)
            case let .text(text):
                text.withCString(encodedAs: UTF16.self, body)
            }
        }

        /// Formats the last Win32 error code.
        private static func lastError() -> String {
            "error \(GetLastError())"
        }
    #endif
}
