@testable import SwiftDuet
import Foundation
import Testing
import WindowsLayerBindings

extension WindowsTests {
    /// The `.local` pages of directories on the network, which Foundation's own resolution of paths loses.
    @MainActor
    @Suite(.serialized)
    struct LocalDirectoryTests {
        /// A new directory with `index.html`, which is deleted after `body`, and its path through the administrative
        /// share of the computer's own drive, `\\localhost\C$`.
        private func withNetworkDirectory(_ body: (_ local: URL, _ network: URL) throws -> Void) throws {
            let local = FileManager.default.temporaryDirectory.appending(path: "SwiftDuet-\(UUID())")
            try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: local) }
            try Data("<p>hi</p>".utf8).write(to: local.appending(path: "index.html"))
            let path = local.windowsPath
            let drive = path.prefix(1)
            let network = URL(fileURLWithPath: #"\\localhost\"# + drive + "$" + path.dropFirst(2))
            try body(local, network)
        }

        @Test(.enabled(if: FileSystem.finalPath(of: #"\\localhost\C$\Windows"#) != nil, "\\\\localhost\\C$ is shared"))
        func filesOnTheNetworkAreFound() throws {
            try withNetworkDirectory { (local: URL, network: URL) throws in
                let directory = LocalDirectory(root: network)
                guard case let .file(url) = directory.resolve(percentEncodedPath: "/index.html") else {
                    Issue.record("index.html was not found in \(directory.root)")
                    return
                }
                let contents = try Data(contentsOf: url)
                #expect(contents == Data("<p>hi</p>".utf8))
                #expect(directory.resolve(percentEncodedPath: "/missing.html") == .notFound)
                #expect(directory.resolve(percentEncodedPath: "/../index.html") == .forbidden)
                _ = local
            }
        }

        @Test func finalPathsHaveNoLongPrefix() throws {
            let temporary = FileManager.default.temporaryDirectory.windowsPath
            let final = try #require(FileSystem.finalPath(of: temporary))
            #expect(!final.hasPrefix(#"\\?\"#))
            #expect(final.dropFirst().hasPrefix(":"))
            #expect(FileSystem.finalPath(of: #"C:\SwiftDuet\does not exist"#) == nil)
        }
    }
}
