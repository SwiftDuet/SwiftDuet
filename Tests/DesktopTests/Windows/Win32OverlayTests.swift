@testable import SwiftDuet
import Foundation
import Synchronization
import Testing
import WinSDK

extension ScreenTests {
    /// Uses real Win32 windows, which are only shown, with their pages, in a session with a screen.
    @MainActor
    @Suite(.serialized)
    struct Win32OverlayTests {
        /// A window with a page of its own, which counts its loads.
        private final class OverlaidWindow: Window {
            /// The page's HTML.
            let html: String
            /// The number of times that the page loaded.
            var loads = 0

            override var page: any Page {
                LiteralPage(html: html)
            }

            init(html: String = "", configuration: WindowConfiguration = .normal) {
                self.html = html
                super.init(
                    title: "",
                    size: Size(width: 400, height: 300),
                    position: .point(Point(x: 120, y: 90)),
                    configuration: configuration
                )
                contentSecurityPolicy = nil
            }

            override func didLoad() {
                loads += 1
            }
        }

        /// What the closures of an overlay write down, on the windows' thread.
        private final class Journal: Sendable {
            /// The threads on which the host was filled.
            let fills = Mutex<[DWORD]>([])
            /// The messages of the host.
            let messages = Mutex<[UINT]>([])
        }

        /// Attaches a window, gives it and its native window to `body`, and detaches it.
        private func withWindow(
            _ window: OverlaidWindow? = nil,
            _ body: (OverlaidWindow, NativeWindow) async throws -> Void
        ) async throws {
            Session.prepare()
            let window = window ?? OverlaidWindow()
            Desktop.shared.attach(window)
            defer { Desktop.shared.detach(window) }
            let native = try #require(window.native)
            await native.settle()
            try await body(window, native)
        }

        /// An overlay whose host is painted with a colour, as `0xBBGGRR`.
        private func overlay(painted color: COLORREF) -> Win32Overlay {
            Win32Overlay { _ in
            } handleMessage: { host, message, wParam, _ in
                guard message == UINT(WM_ERASEBKGND) else {
                    return nil
                }
                var area = RECT()
                GetClientRect(host, &area)
                let brush = CreateSolidBrush(color)
                defer { DeleteObject(brush) }
                FillRect(HDC(bitPattern: UInt(wParam)), &area, brush)
                return 1
            }
        }

        /// An overlay with a text field as large as its host.
        private func overlayWithTextField() -> Win32Overlay {
            Win32Overlay { host in
                _ = "EDIT".withCString(encodedAs: UTF16.self) { name in
                    CreateWindowExW(0, name, nil, DWORD(WS_CHILD | WS_VISIBLE), 0, 0, 400, 300, host, nil, nil, nil)
                }
            }
        }

        /// The hosts in a window, from the one in front.
        private func hosts(in handle: HWND?) -> [HWND] {
            var hosts: [HWND] = []
            var child = GetWindow(handle, UINT(GW_CHILD))
            while let window = child {
                if className(of: window) == "SwiftDuet.Overlay" {
                    hosts.append(window)
                }
                child = GetWindow(window, UINT(GW_HWNDNEXT))
            }
            return hosts
        }

        /// The name of a window's class.
        private func className(of handle: HWND?) -> String {
            var name = [WCHAR](repeating: 0, count: 64)
            let length = GetClassNameW(handle, &name, Int32(name.count))
            return .init(decoding: name.prefix(Int(length)), as: UTF16.self)
        }

        /// A point of a window's content area, in points, as a point of the screen, in pixels.
        private func pixel(at point: Point, of native: NativeWindow) -> POINT {
            let scale = Double(GetDpiForWindow(native.handle)) / 96
            var pixel = POINT(x: LONG(point.x * scale), y: LONG(point.y * scale))
            ClientToScreen(native.handle, &pixel)
            return pixel
        }

        /// The colour of the screen at a point of a window's content area, in points, as `0xBBGGRR`.
        private func color(at point: Point, of native: NativeWindow) -> COLORREF {
            let pixel = pixel(at: point, of: native)
            let screen = GetDC(nil)
            defer { ReleaseDC(nil, screen) }
            return GetPixel(screen, pixel.x, pixel.y)
        }

        /// The window that has the keyboard's focus in the windows' thread.
        private func focus(of native: NativeWindow) -> HWND? {
            var information = GUITHREADINFO()
            information.cbSize = DWORD(MemoryLayout<GUITHREADINFO>.size)
            GetGUIThreadInfo(GetWindowThreadProcessID(native.handle, nil), &information)
            return information.hwndFocus
        }

        // MARK: The host

        @Test func theHostIsAChildOfTheWindowMadeAndFilledOnceOnTheWindowsThread() async throws {
            try await withWindow { window, native in
                let journal = Journal()
                let overlay = Win32Overlay { _ in
                    journal.fills.withLock { $0.append(GetCurrentThreadID()) }
                }
                #expect(overlay.handle == nil)
                window.addOverlay(overlay)
                let host = try #require(overlay.handle)
                #expect(GetParent(host) == native.handle)
                let thread = GetWindowThreadProcessID(native.handle, nil)
                #expect(GetWindowThreadProcessID(host, nil) == thread)

                window.removeOverlays()
                window.addOverlay(overlay)
                #expect(overlay.handle == host)
                #expect(journal.fills.withLock { $0 } == [thread])
            }
        }

        @Test func overlaysAreInTheOrderTheyWereAdded() async throws {
            try await withWindow { window, native in
                let first = Win32Overlay { _ in
                }
                let second = Win32Overlay { _ in
                }
                window.addOverlay(first)
                window.addOverlay(second)
                #expect(hosts(in: native.handle) == [second.handle, first.handle])

                // An overlay added again goes to the top.
                window.addOverlay(first)
                #expect(hosts(in: native.handle) == [first.handle, second.handle])
                #expect(native.overlays.map(\.handle) == [second.handle, first.handle])
            }
        }

        @Test func framesAreMeasuredInPointsFromTheTopLeftCornerOfTheContentArea() async throws {
            try await withWindow { window, native in
                /// The host's rectangle in the content area, in pixels.
                @MainActor func area(of overlay: Win32Overlay) async -> [Double] {
                    await native.settle()
                    var area = RECT()
                    GetWindowRect(overlay.handle, &area)
                    var corner = POINT(x: area.left, y: area.top)
                    ScreenToClient(native.handle, &corner)
                    return [corner.x, corner.y, area.right - area.left, area.bottom - area.top].map(Double.init)
                }
                let scale = Double(GetDpiForWindow(native.handle)) / 96
                let overlay = Win32Overlay { _ in
                }
                // One set before the overlay has a host, and one set afterwards.
                overlay.setFrame(x: 10, y: 20, width: 30, height: 40)
                window.addOverlay(overlay)
                #expect(await area(of: overlay) == [10, 20, 30, 40].map { ($0 * scale).rounded() })
                overlay.setFrame(x: 50, y: 60, width: 100, height: 80)
                #expect(await area(of: overlay) == [50, 60, 100, 80].map { ($0 * scale).rounded() })
            }
        }

        @Test func aHiddenOverlayIsNotVisible() async throws {
            try await withWindow { window, native in
                /// Whether the overlay's host is marked as visible.
                @MainActor func isShowing(_ overlay: Win32Overlay) async -> Bool {
                    await native.settle()
                    return GetWindowLongPtrW(overlay.handle, GWL_STYLE) & LONG_PTR(WS_VISIBLE) != 0
                }
                let overlay = Win32Overlay { _ in
                }
                overlay.isHidden = true
                window.addOverlay(overlay)
                #expect(await !isShowing(overlay))
                overlay.isHidden = false
                #expect(await isShowing(overlay))
                overlay.isHidden = true
                #expect(await !isShowing(overlay))
            }
        }

        @Test func theApplicationHandlesTheMessagesOfTheHostBeforeTheSystem() async throws {
            try await withWindow { window, _ in
                let journal = Journal()
                let overlay = Win32Overlay { _ in
                } handleMessage: { _, message, wParam, lParam in
                    journal.messages.withLock { $0.append(message) }
                    return message == UINT(WM_APP) ? LRESULT(wParam) + lParam : nil
                }
                overlay.setFrame(x: 0, y: 0, width: 50, height: 50)
                window.addOverlay(overlay)
                #expect(journal.messages.withLock { $0.contains(UINT(WM_SIZE)) })
                #expect(SendMessageW(overlay.handle, UINT(WM_APP), 40, 2) == 42)
                #expect(SendMessageW(overlay.handle, UINT(WM_APP) + 1, 40, 2) == 0)
            }
        }

        @Test func aFrameSetBeforeTheOverlayIsAddedReachesWhatFillsTheHost() async throws {
            try await withWindow { window, _ in
                let overlay = Win32Overlay { host in
                    _ = "EDIT".withCString(encodedAs: UTF16.self) { name in
                        CreateWindowExW(0, name, nil, DWORD(WS_CHILD | WS_VISIBLE), 0, 0, 0, 0, host, nil, nil, nil)
                    }
                } handleMessage: { host, message, _, lParam in
                    if message == UINT(WM_SIZE) {
                        let size = UInt32(truncatingIfNeeded: lParam)
                        let field = GetWindow(host, UINT(GW_CHILD))
                        MoveWindow(field, 0, 0, Int32(size & 0xFFFF), Int32(size >> 16), true)
                    }
                    return nil
                }
                overlay.setFrame(x: 10, y: 20, width: 60, height: 40)
                window.addOverlay(overlay)
                var hostArea = RECT()
                GetWindowRect(overlay.handle, &hostArea)
                var fieldArea = RECT()
                GetWindowRect(GetWindow(overlay.handle, UINT(GW_CHILD)), &fieldArea)
                #expect(hostArea.right > hostArea.left && hostArea.bottom > hostArea.top)
                #expect(fieldArea.left == hostArea.left && fieldArea.top == hostArea.top)
                #expect(fieldArea.right == hostArea.right && fieldArea.bottom == hostArea.bottom)
            }
        }

        // MARK: Removing

        @Test func removingOverlaysRemovesOnlyThoseChosenAndKeepsWhatIsInThem() async throws {
            try await withWindow { window, native in
                let first = overlayWithTextField()
                let second = Win32Overlay { _ in
                }
                window.addOverlay(first)
                window.addOverlay(second)
                let field = try #require(GetWindow(first.handle, UINT(GW_CHILD)))

                var asked: [HWND?] = []
                window.removeOverlays { overlay in
                    asked.append(overlay.handle)
                    return overlay === first
                }
                #expect(asked == [first.handle, second.handle])
                #expect(hosts(in: native.handle) == [second.handle])
                #expect(IsWindow(field))
                #expect(GetParent(field) == first.handle)

                // By default, every overlay is removed.
                window.removeOverlays()
                #expect(hosts(in: native.handle).isEmpty)
                #expect(native.overlays.isEmpty)
            }
        }

        @Test func overlaysAreRemovedWhenTheWindowClosesAndCanBeAddedAgain() async throws {
            Session.prepare()
            let window = OverlaidWindow()
            Desktop.shared.attach(window)
            let overlay = overlayWithTextField()
            window.addOverlay(overlay)
            let host = try #require(overlay.handle)
            window.close()
            #expect(window.native == nil)
            #expect(IsWindow(host))

            Desktop.shared.attach(window)
            defer { window.close() }
            let native = try #require(window.native)
            #expect(hosts(in: native.handle).isEmpty)
            window.addOverlay(overlay)
            #expect(hosts(in: native.handle) == [host])
        }

        @Test func addingAnOverlayOfAnotherWindowMovesIt() async throws {
            try await withWindow { first, firstNative in
                try await withWindow { second, secondNative in
                    let overlay = Win32Overlay { _ in
                    }
                    first.addOverlay(overlay)
                    let host = overlay.handle
                    second.addOverlay(overlay)
                    #expect(hosts(in: firstNative.handle).isEmpty)
                    #expect(firstNative.overlays.isEmpty)
                    #expect(hosts(in: secondNative.handle) == [host])

                    // The first window no longer has it, so it doesn't remove it.
                    first.removeOverlays()
                    #expect(hosts(in: secondNative.handle) == [host])
                }
            }
        }

        @Test func releasingAnOverlayDestroysItsHostAndReleasesWhatItHolds() async throws {
            try await withWindow { window, _ in
                weak var held: Journal?
                var host: HWND?
                do {
                    let journal = Journal()
                    held = journal
                    let overlay = Win32Overlay { _ in
                        journal.fills.withLock { $0.append(0) }
                    }
                    window.addOverlay(overlay)
                    host = overlay.handle
                    #expect(IsWindow(host))
                }
                // The window holds it.
                #expect(IsWindow(host))
                window.removeOverlays()
                #expect(await wait(atMost: .seconds(5)) { !IsWindow(host) && held == nil })
            }
            // One that was never added has nothing to destroy.
            weak var held: Journal?
            do {
                let journal = Journal()
                held = journal
                _ = Win32Overlay { _ in
                    journal.fills.withLock { $0.append(0) }
                }
            }
            #expect(held == nil)
        }

        @Test func addingAnOverlayToADetachedWindowIsAProgrammingError() {
            let window = OverlaidWindow()
            let overlay = Win32Overlay { _ in
            }
            let recorder = ProgrammingErrorRecorder()
            ProgrammingErrors.$recorder.withValue(recorder) {
                window.addOverlay(overlay)
                window.removeOverlays()
            }
            #expect(recorder.messages == ["OverlaidWindow.addOverlay(_:) was called on a window that is not attached"])
            #expect(overlay.handle == nil)
        }

        // MARK: Above the page

        /// Whether the windows below are shown on a screen that the tests can read.
        private static let needsScreen: Comment = "WebView2 needs a session with a screen, unlike SSH's"

        @Test(.enabled(if: Session.hasScreen, needsScreen), arguments: [true, false])
        func overlaysAreAboveThePageWhetherTheyWereAddedBeforeItOrAfter(isAddedBefore: Bool) async throws {
            let shown = OverlaidWindow(
                html: #"<body style="margin: 0; background: #0000ff">"#,
                configuration: .normal.floating(true)
            )
            try await withWindow(shown) { window, native in
                let overlay = overlay(painted: 0x0000FF)
                overlay.setFrame(x: 100, y: 100, width: 100, height: 100)
                if isAddedBefore {
                    window.addOverlay(overlay)
                }
                #expect(await wait { window.loads == 1 })
                if !isAddedBefore {
                    window.addOverlay(overlay)
                }
                window.show()
                let inside = Point(x: 150, y: 150)
                let outside = Point(x: 250, y: 150)
                let isDrawn = await wait(atMost: .seconds(10)) {
                    color(at: inside, of: native) == 0x0000FF && color(at: outside, of: native) == 0xFF0000
                }
                let colors = [inside, outside].map { String(color(at: $0, of: native), radix: 16) }
                #expect(isDrawn, "the overlay is \(colors[0]), and the page \(colors[1])")
                // It takes the clicks in its rectangle, and the page the others.
                #expect(WindowFromPoint(pixel(at: inside, of: native)) == overlay.handle)
                let elsewhere = WindowFromPoint(pixel(at: outside, of: native))
                #expect(elsewhere != overlay.handle && elsewhere != native.handle)

                overlay.isHidden = true
                #expect(await wait(atMost: .seconds(10)) { color(at: inside, of: native) == 0xFF0000 })
            }
        }

        @Test(.enabled(if: Session.hasScreen, needsScreen))
        func overlaysAreBelowTheEdgesOfAWindowWithoutAFrame() async throws {
            let frameless = OverlaidWindow(configuration: .normal.frameless(true).floating(true))
            try await withWindow(frameless) { window, native in
                #expect(await wait { window.loads == 1 })
                window.show()
                let overlay = overlay(painted: 0x0000FF)
                overlay.setFrame(x: 0, y: 0, width: 400, height: 300)
                window.addOverlay(overlay)
                let edge = Point(x: 2, y: 150)
                #expect(await wait(atMost: .seconds(10)) { color(at: edge, of: native) == 0x0000FF })
                #expect(className(of: WindowFromPoint(pixel(at: edge, of: native))) == "SwiftDuet.ResizeBorder")
                #expect(WindowFromPoint(pixel(at: Point(x: 200, y: 150), of: native)) == overlay.handle)
            }
        }

        @Test(.enabled(if: Session.hasScreen, needsScreen))
        func theKeyboardGoesBackToTheOverlayThatHadIt() async throws {
            try await withWindow { window, native in
                #expect(await wait { window.loads == 1 })
                window.show()
                let overlay = overlayWithTextField()
                overlay.setFrame(x: 0, y: 0, width: 100, height: 100)
                window.addOverlay(overlay)
                let field = GetWindow(overlay.handle, UINT(GW_CHILD))
                // The focus belongs to a thread, so a click, which its own window handles, gives it.
                SendMessageW(field, UINT(WM_LBUTTONDOWN), 0, 0)
                SendMessageW(field, UINT(WM_LBUTTONUP), 0, 0)
                #expect(focus(of: native) == field)

                // What the system sends when the user goes to another window, and when they come back.
                SendMessageW(native.handle, UINT(WM_ACTIVATE), WPARAM(WA_INACTIVE), 0)
                SendMessageW(native.handle, UINT(WM_ACTIVATE), WPARAM(WA_ACTIVE), 0)
                #expect(focus(of: native) == field)

                // Without the overlay, the page has the keyboard.
                window.removeOverlays()
                #expect(await wait(atMost: .seconds(5)) { focus(of: native) != field })
            }
        }
    }
}
