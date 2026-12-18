import Foundation
import SwiftDuet
import Testing

/// Disables transparent huge pages for the process.
struct TransparentHugePagesTests {
    @Test func theKernelReportsThemDisabled() throws {
        Desktop.Linux.disableTransparentHugePages()
        let status = try String(contentsOfFile: "/proc/self/status", encoding: .utf8)
        let line = try #require(status.split(separator: "\n").first { $0.hasPrefix("THP_enabled:") })
        #expect(line.split(whereSeparator: \.isWhitespace).last == "0")
    }
}
