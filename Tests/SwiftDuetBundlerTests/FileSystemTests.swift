@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing

/// sd-cli bundle's file operations: the permissions of what it copies, and the files it leaves out.
struct FileSystemTests {
    /// The permissions of a file or a directory.
    private func permissions(_ path: String) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber).intValue
    }

    /// Sets the permissions of a file or a directory.
    private func setPermissions(_ permissions: Int, of path: String) throws {
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: path)
    }

    @Test func `A copy of a read-only file can be written by its owner, and keeps its other permissions`() throws {
        let root = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(root) }
        let licence = root.appendingPathComponent("Licence.txt")
        try FileSystem.write(Data("MIT".utf8), to: licence)
        try setPermissions(0o444, of: licence)
        defer { try? setPermissions(0o644, of: licence) }

        let copy = root.appendingPathComponent("Copy.txt")
        try FileSystem.copy(licence, to: copy)
        #expect(FileManager.default.isWritableFile(atPath: copy))
        #expect(try FileSystem.read(copy) == Array("MIT".utf8))
        #expect(try permissions(licence) & 0o200 == 0)
        #if !os(Windows)
            #expect(try permissions(copy) == 0o644)
        #endif

        let kept = root.appendingPathComponent("Kept.txt")
        try FileSystem.copy(licence, to: kept, keepingPermissions: true)
        defer { try? setPermissions(0o644, of: kept) }
        #expect(!FileManager.default.isWritableFile(atPath: kept))
    }

    #if !os(Windows)
        @Test func `A copy of a read-only directory can be written in, and its links are left as they are`() throws {
            let root = try FileSystem.temporaryDirectory()
            defer { try? FileSystem.remove(root) }
            let source = root.appendingPathComponent("Licenses")
            let outside = root.appendingPathComponent("Outside.txt")
            try FileSystem.createDirectory(source)
            try FileSystem.write(Data(), to: source.appendingPathComponent("A.txt"))
            try FileSystem.write(Data(), to: source.appendingPathComponent("run"))
            try FileSystem.write(Data(), to: outside)
            try FileManager.default.createSymbolicLink(
                atPath: source.appendingPathComponent("Link.txt"),
                withDestinationPath: outside
            )
            try setPermissions(0o444, of: outside)
            try setPermissions(0o444, of: source.appendingPathComponent("A.txt"))
            try setPermissions(0o555, of: source.appendingPathComponent("run"))
            try setPermissions(0o555, of: source)
            defer {
                try? setPermissions(0o755, of: source)
                try? setPermissions(0o644, of: outside)
            }

            let copy = root.appendingPathComponent("Copy")
            try FileSystem.copy(source, to: copy)
            #expect(try permissions(copy) == 0o755)
            #expect(try permissions(copy.appendingPathComponent("A.txt")) == 0o644)
            #expect(try permissions(copy.appendingPathComponent("run")) == 0o755)
            #expect(try permissions(outside) == 0o444)
        }
    #endif

    @Test func `The files of a name are removed from a directory and from the directories in it`() throws {
        let root = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(root) }
        let frontend = root.appendingPathComponents(["Resources", "Frontend"])
        try FileSystem.createDirectory(frontend)
        try FileSystem.write(Data(), to: root.appendingPathComponent(".gitignore"))
        try FileSystem.write(Data(), to: frontend.appendingPathComponent(".gitignore"))
        try FileSystem.write(Data(), to: frontend.appendingPathComponent("index.html"))

        #expect(try FileSystem.removeFiles(named: ".gitignore", in: root) == 2)
        #expect(!FileSystem.exists(root.appendingPathComponent(".gitignore")))
        #expect(!FileSystem.exists(frontend.appendingPathComponent(".gitignore")))
        #expect(FileSystem.exists(frontend.appendingPathComponent("index.html")))
    }
}
