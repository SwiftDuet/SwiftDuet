import Foundation
import PathWorks
#if os(Windows)
    import WinSDK
#endif

// MARK: - WindowsSDK

/// Where the Windows SDK's tools are.
enum WindowsSDK {
    /// The Windows SDK's `rc.exe` for this computer's architecture, in the newest version of the SDK that has it, under
    /// the directory that the registry's `KitsRoot10` names; `nil` if there's none, or elsewhere than on Windows.
    static func resourceCompiler() -> String? {
        #if os(Windows)
            guard let root = kitsRoot() else {
                return nil
            }
            #if arch(arm64)
                let architecture = "arm64"
            #else
                let architecture = "x64"
            #endif
            let bin = Paths.absolute(root).appendingPathComponent("bin")
            let versions = (try? FileManager.default.contentsOfDirectory(atPath: bin)) ?? []
            let candidates = versions.compactMap { version -> (numbers: [Int], path: String)? in
                let numbers = version.split(separator: ".").compactMap { Int($0) }
                guard !numbers.isEmpty else {
                    return nil
                }
                return (numbers, bin.appendingPathComponents([version, architecture, "rc.exe"]))
            }
            return candidates.sorted { $0.numbers.lexicographicallyPrecedes($1.numbers) }.reversed()
                .first { FileManager.default.isExecutableFile(atPath: $0.path) }?.path
        #else
            return nil
        #endif
    }

    #if os(Windows)
        /// The registry's `KitsRoot10`, in `HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows Kits\Installed Roots`, in the
        /// 64-bit view or the 32-bit one, where the SDK's installer writes it.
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

// MARK: - ExecutableResources

/// Puts resources into a Windows executable, with Windows's `BeginUpdateResourceW`, `UpdateResourceW` and
/// `EndUpdateResourceW`.
enum ExecutableResources {
    /// Adds resources to an executable, replacing those of the same type, name and language.
    ///
    /// - Parameters:
    ///   - executable: The executable's absolute path.
    ///   - entries: The resources, as a compiled resource file has them.
    /// - Throws: ``BundlerError`` if Windows can't change the executable, or elsewhere than on Windows.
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
        /// Calls a closure with a resource's type or name as Windows takes it: a number as `MAKEINTRESOURCEW` makes it,
        /// or a text in UTF-16.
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

        /// The last error of Windows, as its number.
        private static func lastError() -> String {
            "error \(GetLastError())"
        }
    #endif
}
