import Foundation
import PathWorks
#if os(Windows)
    import WinSDK
#endif

// MARK: - SHA256

/// Incremental SHA-256 hasher backed by Windows CryptoAPI (`CryptCreateHash` with `CALG_SHA_256`), used on Windows so
/// unoptimised `swift run` debug builds do not spend excessive time in pure-Swift hashing.
///
/// ```swift
/// var hash = try SHA256()
/// try hash.update(Array("abc".utf8))
/// let digest = try hash.finalize()    // ba7816bf…
/// ```
struct SHA256: ~Copyable {
    #if os(Windows)
        /// CryptoAPI provider handle.
        private let provider: HCRYPTPROV
        /// CryptoAPI hash handle.
        private let hash: HCRYPTHASH
    #endif

    /// Initialises a SHA-256 hasher (throws off Windows or if CryptoAPI fails).
    ///
    /// - Throws: ``BundlerError`` if initialisation fails or when called outside Windows.
    init() throws(BundlerError) {
        #if os(Windows)
            var provider: HCRYPTPROV = 0
            guard CryptAcquireContextW(&provider, nil, nil, DWORD(PROV_RSA_AES), DWORD(CRYPT_VERIFYCONTEXT)) else {
                throw BundlerError("Windows can't compute a SHA-256 digest: error \(GetLastError())")
            }
            var hash: HCRYPTHASH = 0
            // `CALG_SHA_256`, which Swift doesn't import because it's made of other macros.
            let sha256Algorithm = ALG_ID(ALG_CLASS_HASH | ALG_TYPE_ANY | ALG_SID_SHA_256)
            guard CryptCreateHash(provider, sha256Algorithm, 0, 0, &hash) else {
                let error = GetLastError()
                CryptReleaseContext(provider, 0)
                throw BundlerError("Windows can't compute a SHA-256 digest: error \(error)")
            }
            self.provider = provider
            self.hash = hash
        #else
            throw BundlerError("sd-cli bundle computes SHA-256 digests only on Windows")
        #endif
    }

    deinit {
        #if os(Windows)
            CryptDestroyHash(hash)
            CryptReleaseContext(provider, 0)
        #endif
    }

    /// Feeds additional bytes into the hash.
    ///
    /// - Throws: ``BundlerError`` if CryptoAPI fails.
    mutating func update(_ bytes: [UInt8]) throws(BundlerError) {
        #if os(Windows)
            let added = bytes.withUnsafeBufferPointer { pointer in
                CryptHashData(hash, pointer.baseAddress, DWORD(pointer.count), 0)
            }
            guard added else {
                throw BundlerError("Windows can't compute a SHA-256 digest: error \(GetLastError())")
            }
        #endif
    }

    /// Completes the hash and returns the 32-byte digest.
    ///
    /// - Throws: ``BundlerError`` if CryptoAPI fails.
    consuming func finalize() throws(BundlerError) -> [UInt8] {
        #if os(Windows)
            var digest = [UInt8](repeating: 0, count: 32)
            var size = DWORD(digest.count)
            guard CryptGetHashParam(hash, DWORD(HP_HASHVAL), &digest, &size, 0), size == 32 else {
                throw BundlerError("Windows can't compute a SHA-256 digest: error \(GetLastError())")
            }
            return digest
        #else
            return []
        #endif
    }
}

// MARK: - FolderDigest

/// Computes a deterministic digest covering all file names and contents inside a folder.
enum FolderDigest {
    /// Computes the lowercase 64-character hex SHA-256 digest over all files in `folder`, ordered by `/` relative path.
    ///
    /// On Windows, feeds each path, a NUL byte, 8-byte little-endian length, and file bytes through CryptoAPI.
    /// Elsewhere, delegates to `sha256sum`.
    ///
    /// - Parameters:
    ///   - folder: Absolute path to the folder.
    ///   - toolbox: Resolved tools (including `sha256sum` on non-Windows hosts).
    ///   - temporaryDirectory: Temporary directory for intermediate digest manifests on non-Windows hosts.
    /// - Returns: 64-character hex digest string.
    /// - Throws: ``BundlerError`` if reading files or running `sha256sum` fails.
    static func sha256(of folder: String, toolbox: Toolbox, temporaryDirectory: String) throws(BundlerError) -> String {
        let files = try self.files(in: folder)
        #if os(Windows)
            var hash = try SHA256()
            for file in files {
                let bytes = try FileSystem.read(folder.appendingPathComponent(file))
                try hash.update(Array(file.utf8) + [0])
                try hash.update((0 ..< 8).map { UInt8(truncatingIfNeeded: UInt64(bytes.count) >> (UInt64($0) * 8)) })
                try hash.update(bytes)
            }
            return try hash.finalize().map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        #else
            let sha256sum = toolbox.path(of: .sha256sum)
            let lines = try Subprocess.run(sha256sum, ["-b", "--"] + files, in: folder)
            let list = temporaryDirectory.appendingPathComponent("Digests")
            try FileSystem.write(Data(lines.utf8), to: list)
            let digest = try Subprocess.run(sha256sum, ["-b", "--", list]).prefix(64)
            guard digest.count == 64, digest.allSatisfy(\.isHexDigit) else {
                throw BundlerError("sha256sum doesn't give a digest of \(folder)")
            }
            return .init(digest)
        #endif
    }

    /// Sorted relative `/` paths of all regular files beneath `folder`.
    private static func files(in folder: String) throws(BundlerError) -> [String] {
        guard let enumerator = FileManager.default.enumerator(atPath: folder) else {
            throw BundlerError("\(folder) can't be read")
        }
        var files: [String] = []
        while let item = enumerator.nextObject() as? String {
            let relative = item.replacingOccurrences(of: "\\", with: "/")
            var isDirectory: ObjCBool = false
            let path = folder.appendingPathComponent(relative)
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue {
                files.append(relative)
            }
        }
        return files.sorted()
    }
}
