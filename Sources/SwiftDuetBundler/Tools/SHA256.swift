import Foundation
import PathWorks
#if os(Windows)
    import WinSDK
#endif

// MARK: - SHA256

/// The SHA-256 digest of bytes given in parts, computed by Windows's CryptoAPI (`CryptCreateHash` with
/// `CALG_SHA_256`), which only Windows has; sd-cli bundle needs it only there, and Swift's own would be slow in the
/// debug build that `swift run` makes.
///
/// ```swift
/// var hash = try SHA256()
/// try hash.update(Array("abc".utf8))
/// let digest = try hash.finalize()    // ba7816bf…
/// ```
struct SHA256: ~Copyable {
    #if os(Windows)
        /// The cryptographic provider.
        private let provider: HCRYPTPROV
        /// The hash object.
        private let hash: HCRYPTHASH
    #endif

    /// Starts a digest.
    ///
    /// - Throws: ``BundlerError`` if Windows can't, or elsewhere than on Windows.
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

    /// Adds bytes.
    ///
    /// - Throws: ``BundlerError`` if Windows can't.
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

    /// The digest of the bytes given, 32 bytes.
    ///
    /// - Throws: ``BundlerError`` if Windows can't.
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

/// The digest of a folder's files, which changes when any of them, or their names, change.
enum FolderDigest {
    /// The SHA-256 digest of every file in a folder and its subfolders, in hexadecimal, in the order of their relative
    /// paths, with `/` between their components.
    ///
    /// On Windows, it's the digest of each path, a 0, the file's size in 8 bytes and its bytes, computed by Windows's
    /// CryptoAPI. Elsewhere, it's `sha256sum`'s digest of the lines that `sha256sum` writes for the files, run in the
    /// folder.
    ///
    /// - Parameters:
    ///   - folder: The folder's absolute path.
    ///   - toolbox: The tools, with `sha256sum` elsewhere than on Windows.
    ///   - temporaryDirectory: A directory for the list of the files' digests, elsewhere than on Windows.
    /// - Returns: The digest, 64 hexadecimal digits.
    /// - Throws: ``BundlerError`` if a file can't be read, or the digest can't be computed.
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

    /// The relative paths of the files in a folder and its subfolders, with `/` between their components, sorted.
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
