@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing
#if os(Windows)
    import WinSDK
#endif

/// Which files the bundler takes for tools that it can run.
struct ToolboxTests {
    @Test func `A file that doesn't exist isn't executable`() throws {
        let root = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(root) }
        #expect(!Toolbox.isExecutable(root.appendingPathComponent("missing.exe")))
        #expect(!ExecutionAlias.exists(at: root))
    }

    #if os(Windows)
        @Test func `An app execution alias is executable`() throws {
            let root = try FileSystem.temporaryDirectory()
            defer { try? FileSystem.remove(root) }
            let path = root.appendingPathComponent("alias.exe")
            try Self.makeAlias(at: path)
            defer { _ = path.withCString(encodedAs: UTF16.self) { DeleteFileW($0) } }
            #expect(ExecutionAlias.exists(at: path))
            #expect(Toolbox.isExecutable(path))
        }

        /// Makes an app execution alias at `path`, of a package that doesn't exist.
        private static func makeAlias(at path: String) throws {
            let file = path.withCString(encodedAs: UTF16.self) {
                CreateFileW(
                    $0,
                    DWORD(GENERIC_WRITE),
                    0,
                    nil,
                    DWORD(CREATE_NEW),
                    DWORD(FILE_FLAG_OPEN_REPARSE_POINT),
                    nil
                )
            }
            let handle = try #require(file != INVALID_HANDLE_VALUE ? file : nil)
            defer { CloseHandle(handle) }
            // Version 3 of the content: the package, the application, the executable and the application's type.
            let content = [UInt16(3), 0] + Array("Tests_1\0Tests_1!App\0C:\\missing.exe\00\0".utf16)
            // A `REPARSE_DATA_BUFFER`: the tag, the content's size in bytes and a reserved field.
            var buffer = [UInt16(0x001B), 0x8000, UInt16(content.count * 2), 0] + content
            var written: DWORD = 0
            // `FSCTL_SET_REPARSE_POINT`, whose macro Swift doesn't import.
            let isMade = DeviceIoControl(
                handle,
                0x0009_00A4,
                &buffer,
                DWORD(buffer.count * 2),
                nil,
                0,
                &written,
                nil
            )
            try #require(isMade, "error \(GetLastError())")
        }
    #endif
}
