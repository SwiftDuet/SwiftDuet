@testable import SwiftDuetGenerator
import Foundation
import Testing

/// Which changes the watcher reacts to, and how it reports them.
@MainActor
@Suite(.serialized)
struct WatcherTests {
    @Test(arguments: [
        (FileEvent(path: "/p/Sources/Main.swift"), true),
        (FileEvent(path: "/p/Sources/Deep/Item.swift"), true),
        (FileEvent(path: "/p/Sources/Web/Main.js"), false),
        (FileEvent(path: "/p/Sources/notes.txt"), false),
        (FileEvent(path: "/p/Sources/.build/X.swift"), false),
        (FileEvent(path: "/p/Sources/.Main.swift"), false),
        (FileEvent(path: "/p/Other/Main.swift"), false),
        (FileEvent(path: "/p/Sources/New", isDirectory: true, changesStructure: true), true),
        (FileEvent(path: "/p/Sources/Web", isDirectory: true), false),
        (FileEvent(path: "/p/Sources/Link", isSymbolicLink: true, changesStructure: true), true),
        (FileEvent(path: "/p/Sources", needsRescan: true), true),
        (FileEvent(path: "/p/Loose.swift"), true),
        (FileEvent(path: "/p/Sibling.swift"), false),
    ])
    func relevantEvents(event: FileEvent, expected: Bool) {
        let relevant = SourceWatcher.isRelevant(event, directories: ["/p/Sources"], files: ["/p/Loose.swift"])
        #expect(relevant == expected)
    }

    @Test func rootsLeaveOutNestedDirectories() {
        let collection = SourceCollector.Collection(
            files: [],
            directories: ["/p/Sources", "/p/Sources/Deep", "/q/Linked"],
            explicitFiles: ["/p/Sources/Main.swift", "/r/Loose.swift"]
        )
        #expect(SourceWatcher.roots(of: collection) == ["/p/Sources", "/q/Linked", "/r"])
    }

    /// Counts the times a watcher on a sandbox's `Sources` calls back, and changes the sandbox.
    @MainActor
    final class Probe {
        let sandbox: Sandbox
        var calls = 0
        var watcher: SourceWatcher?

        /// Creates a sandbox with a Swift file, and a watcher of its `Sources` that uses `method` and waits
        /// `settleDelay` seconds for changes to settle.
        init(method: SourceWatcher.Method, settleDelay: TimeInterval = 0.1) throws {
            sandbox = try Sandbox()
            try sandbox.write("Sources/Main.swift", "struct Main {}")
            try sandbox.write("Elsewhere/Far.swift", "struct Far {}")
            watcher = SourceWatcher(
                inputs: ["Sources"],
                currentDirectory: sandbox.root,
                settleDelay: settleDelay,
                method: method
            ) { [unowned self] in
                calls += 1
                watcher?.refresh()
            }
            watcher?.start()
        }

        /// Waits for the events of the files written before the watcher started, which FSEvents can still deliver, and
        /// forgets the calls they caused.
        func settle() async throws {
            try await Task.sleep(for: .milliseconds(500))
            calls = 0
        }

        /// Waits until the watcher has called back `count` times, or `timeout` has passed.
        func waitForCalls(_ count: Int, timeout: Duration = .seconds(5)) async -> Bool {
            let clock = ContinuousClock()
            let deadline = clock.now + timeout
            while calls < count, clock.now < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
            return calls >= count
        }
    }

    @Test(arguments: [SourceWatcher.Method.automatic, .polling(interval: 0.05)])
    func swiftChangesCallBackOnceTheySettle(method: SourceWatcher.Method) async throws {
        let probe = try Probe(method: method)
        defer { probe.watcher?.stop() }
        try await probe.settle()

        try probe.sandbox.write("Web/Main.js", "// generated")
        try probe.sandbox.write("Sources/notes.txt", "notes")
        try probe.sandbox.write("Sources/.hidden/Hidden.swift", "struct Hidden {}")
        try await Task.sleep(for: .milliseconds(600))
        #expect(probe.calls == 0)

        for index in 0 ..< 3 {
            try probe.sandbox.write("Sources/Main.swift", "struct Main { var a\(index) = 0 }")
        }
        #expect(await probe.waitForCalls(1))
        try await Task.sleep(for: .milliseconds(400))
        #expect(probe.calls == 1)

        try probe.sandbox.write("Sources/Deep/Item.swift", "struct Item {}")
        #expect(await probe.waitForCalls(2))

        // Windows makes symbolic links only for an administrator or in Developer Mode.
        guard SymbolicLinks.canBeMade else {
            return
        }
        try probe.sandbox.link("Sources/Linked", to: "../Elsewhere")
        #expect(await probe.waitForCalls(3))
        try await Task.sleep(for: .milliseconds(300))
        try probe.sandbox.write("Elsewhere/Far.swift", "struct Far { var b = 0 }")
        #expect(await probe.waitForCalls(4))

        try FileManager.default.removeItem(at: probe.sandbox.url("Sources/Linked"))
        #expect(await probe.waitForCalls(5))
    }

    @Test func stoppingDropsWaitingChanges() async throws {
        // A second to settle, so that a slow machine still stops the watcher before the change settles.
        let probe = try Probe(method: .automatic, settleDelay: 1)
        try await probe.settle()
        try probe.sandbox.write("Sources/Main.swift", "struct Main { var a = 0 }")
        try await Task.sleep(for: .milliseconds(100))
        probe.watcher?.stop()
        try probe.sandbox.write("Sources/Main.swift", "struct Main { var b = 0 }")
        try await Task.sleep(for: .milliseconds(1500))
        #expect(probe.calls == 0)
    }

    #if os(Linux)
        @Test func inotifyReportsEachChange() async throws {
            let sandbox = try Sandbox()
            try sandbox.write("Sources/Main.swift", "struct Main {}")
            try sandbox.write("Elsewhere/Far.swift", "struct Far {}")
            try sandbox.link("Sources/Old", to: "../Elsewhere")
            let sources = Paths.text(of: sandbox.url("Sources"))
            var events: [FileEvent] = []
            let stream = try #require(InotifyStream { events += $0 })
            #expect(stream.watch([sources], symbolicLinks: [sources + "/Old"]))

            /// Waits until an event for `path` has arrived, and returns the first.
            func event(_ path: String) async -> FileEvent? {
                for _ in 0 ..< 100 where !events.contains(where: { $0.path == path }) {
                    try? await Task.sleep(for: .milliseconds(20))
                }
                return events.first { $0.path == path }
            }

            try sandbox.write("Sources/Main.swift", "struct Main { var a = 0 }")
            #expect(await event(sources + "/Main.swift") == FileEvent(path: sources + "/Main.swift"))
            try FileManager.default.createDirectory(at: sandbox.url("Sources/Deep"), withIntermediateDirectories: false)
            #expect(await event(sources + "/Deep")
                == FileEvent(path: sources + "/Deep", isDirectory: true, changesStructure: true))
            try sandbox.link("Sources/New", to: "../Elsewhere")
            #expect(await event(sources + "/New")
                == FileEvent(path: sources + "/New", isSymbolicLink: true, changesStructure: true))
            try FileManager.default.removeItem(at: sandbox.url("Sources/Old"))
            #expect(await event(sources + "/Old")
                == FileEvent(path: sources + "/Old", isSymbolicLink: true, changesStructure: true))

            let moved = Paths.text(of: sandbox.url("Moved"))
            try FileManager.default.moveItem(at: sandbox.url("Sources"), to: sandbox.url("Moved"))
            #expect(await event(sources)
                == FileEvent(path: sources, isDirectory: true, needsRescan: true))
            // Watching the directory under its new name keeps its watch.
            #expect(stream.watch([moved], symbolicLinks: []))
            events = []
            try sandbox.write("Moved/Main.swift", "struct Main { var b = 0 }")
            #expect(await event(moved + "/Main.swift") == FileEvent(path: moved + "/Main.swift"))
            #expect(!events.contains { $0.path.hasPrefix(sources + "/") })
        }
    #endif
}
