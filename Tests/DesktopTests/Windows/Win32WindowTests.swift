@testable import SwiftDuet
import Foundation
import Testing
import WindowsLayer
import WinSDK

extension ScreenTests {
    /// Uses real, hidden Win32 windows.
    @MainActor
    @Suite(.serialized)
    struct Win32WindowTests {
        /// A window that writes down its events.
        private final class EventWindow: Window {
            /// The page that ``page`` returns.
            var shownPage: any Page

            override var page: any Page {
                shownPage
            }

            init(
                page: any Page,
                title: String = "",
                size: Size? = nil,
                position: WindowPosition = .cascade,
                configuration: WindowConfiguration = .normal
            ) {
                shownPage = page
                super.init(title: title, size: size, position: position, configuration: configuration)
            }

            var events: [String] = []

            override func didResize(to size: Size) {
                events.append("resize \(Int(size.width.rounded()))x\(Int(size.height.rounded()))")
            }

            override func didMove(to position: Point) {
                events.append("move")
            }

            override func didMinimize() {
                events.append("minimize")
            }

            override func didMaximize() {
                events.append("maximize")
            }

            override func didRestore() {
                events.append("restore")
            }

            override func didEnterFullScreen() {
                events.append("enterFullScreen")
            }

            override func didExitFullScreen() {
                events.append("exitFullScreen")
            }

            override func didGainFocus() {
                events.append("focus")
            }

            override func didLoseFocus() {
                events.append("blur")
            }

            override func shouldClose() async -> Bool {
                events.append("ask")
                return false
            }

            override func didClose() {
                events.append("close")
            }
        }

        /// Attaches a window, gives it and its native window to `body`, and detaches it.
        private func withWindow(
            size: Size? = Size(width: 400, height: 300),
            position: WindowPosition = .point(Point(x: 120, y: 90)),
            configuration: WindowConfiguration = .normal,
            _ body: (EventWindow, NativeWindow) async throws -> Void
        ) async throws {
            Session.prepare()
            let window = EventWindow(
                page: LiteralPage(html: ""),
                title: "Título",
                size: size,
                position: position,
                configuration: configuration
            )
            Desktop.shared.attach(window)
            defer { Desktop.shared.detach(window) }
            let native = try #require(window.native)
            await native.settle()
            try await body(window, native)
        }

        /// The text of a window's title bar.
        private func title(of handle: HWND?) -> String {
            var buffer = [WCHAR](repeating: 0, count: 256)
            let length = GetWindowTextW(handle, &buffer, Int32(buffer.count))
            return .init(decoding: buffer.prefix(Int(length)), as: UTF16.self)
        }

        /// Whether a window has all the given styles.
        private func has(_ styles: Int32..., in handle: HWND?) -> Bool {
            styles.allSatisfy { GetWindowLongPtrW(handle, GWL_STYLE) & LONG_PTR($0) == LONG_PTR($0) }
        }

        /// Whether a window has all the given extended styles.
        private func hasExtended(_ styles: Int32..., in handle: HWND?) -> Bool {
            styles.allSatisfy { GetWindowLongPtrW(handle, GWL_EXSTYLE) & LONG_PTR($0) == LONG_PTR($0) }
        }

        /// Whether a window is marked as visible. `IsWindowVisible` also asks the desktop, which isn't visible itself
        /// in a session without a screen, such as that of a service.
        private func isShowing(_ handle: HWND?) -> Bool {
            GetWindowLongPtrW(handle, GWL_STYLE) & LONG_PTR(WS_VISIBLE) != 0
        }

        /// Whether two lengths differ by a point at most, which rounding to whole pixels can cause.
        private func isClose(_ first: Double, _ second: Double) -> Bool {
            abs(first - second) <= 1
        }

        @Test func createsAHiddenWindowWithTheSizeAndPositionAsked() async throws {
            try await withWindow { window, native in
                #expect(IsWindow(native.handle))
                #expect(!isShowing(native.handle))
                #expect(!window.isVisible)
                #expect(isClose(native.contentSize.width, 400))
                #expect(isClose(native.contentSize.height, 300))
                #expect(isClose(native.position.x, 120))
                #expect(isClose(native.position.y, 90))
                #expect(title(of: native.handle) == "Título")
                #expect(window.events.isEmpty)
            }
        }

        @Test func theContentAreaIsWhatWin32CallsTheClientArea() async throws {
            try await withWindow { _, native in
                var client = RECT()
                GetClientRect(native.handle, &client)
                let scale = Double(GetDpiForWindow(native.handle)) / 96
                #expect(isClose(native.contentSize.width, Double(client.right) / scale))
                #expect(isClose(native.contentSize.height, Double(client.bottom) / scale))
                #expect(native.frame.size.width > native.contentSize.width)
                #expect(native.frame.size.height > native.contentSize.height)
            }
        }

        @Test func windowsAreCenteredInTheVisibleArea() async throws {
            try await withWindow(position: .center) { _, native in
                let area = native.screenArea
                let frame = native.frame
                #expect(area.size.width > 0)
                #expect(isClose(frame.origin.x - area.origin.x, area.maxX - frame.maxX))
                #expect(isClose(frame.origin.y - area.origin.y, area.maxY - frame.maxY))
            }
        }

        @Test func changesMadeBySwiftReachTheWindowAndAreReported() async throws {
            try await withWindow { window, native in
                window.title = "Outro"
                await native.settle()
                #expect(title(of: native.handle) == "Outro")

                window.size = Size(width: 500, height: 350)
                await native.settle()
                #expect(isClose(native.contentSize.width, 500))
                #expect(isClose(native.contentSize.height, 350))
                #expect(isClose(native.position.x, 120))
                #expect(window.events == ["resize 500x350"])

                window.position = Point(x: 200, y: 160)
                await native.settle()
                #expect(isClose(native.position.x, 200))
                #expect(isClose(native.position.y, 160))
                #expect(isClose(native.contentSize.width, 500))
                #expect(window.events == ["resize 500x350", "move"])
            }
        }

        @Test func showingAndHidingChangeTheVisibility() async throws {
            try await withWindow { window, native in
                window.show()
                await native.settle()
                #expect(isShowing(native.handle))
                #expect(window.isVisible)
                window.hide()
                await native.settle()
                #expect(!isShowing(native.handle))
                #expect(!window.isVisible)
            }
        }

        @Test func minimizingMaximizingAndRestoringAreReportedOnce() async throws {
            try await withWindow { window, native in
                window.show()
                await native.settle()
                let (size, position) = (native.contentSize, native.position)
                window.events = []

                ShowWindow(native.handle, SW_MINIMIZE)
                await native.settle()
                #expect(window.events.filter { $0 == "minimize" }.count == 1)
                #expect(!window.events.contains("move"))
                #expect(!window.events.contains { $0.hasPrefix("resize") })
                // A minimized window is off the screen, but keeps the frame it goes back to.
                #expect(isClose(native.contentSize.width, size.width))
                #expect(isClose(native.contentSize.height, size.height))
                #expect(isClose(native.position.x, position.x))
                #expect(isClose(native.position.y, position.y))

                window.events = []
                ShowWindow(native.handle, SW_RESTORE)
                await native.settle()
                #expect(window.events.filter { $0 == "restore" }.count == 1)

                window.events = []
                ShowWindow(native.handle, SW_MAXIMIZE)
                await native.settle()
                #expect(window.events.filter { $0 == "maximize" }.count == 1)
                #expect(window.events.contains { $0.hasPrefix("resize") })
            }
        }

        @Test func theWindowMinimizesMaximizesAndRestoresItself() async throws {
            try await withWindow { window, native in
                window.show()
                await native.settle()
                window.events = []

                window.minimize()
                await native.settle()
                #expect(IsIconic(native.handle))
                #expect(window.isMinimized)
                #expect(!window.isMaximized)
                #expect(window.events.filter { $0 == "minimize" }.count == 1)

                // A minimized window comes back maximized.
                window.events = []
                window.maximize()
                await native.settle()
                #expect(IsZoomed(native.handle))
                #expect(!window.isMinimized)
                #expect(window.isMaximized)
                #expect(window.events.filter { $0 == "maximize" }.count == 1)

                window.events = []
                window.restore()
                await native.settle()
                #expect(!IsZoomed(native.handle))
                #expect(!window.isMaximized)
                #expect(window.events.filter { $0 == "restore" }.count == 1)
                #expect(isClose(native.contentSize.width, 400))
                #expect(isClose(native.contentSize.height, 300))

                // A window that is neither stays as it is.
                window.events = []
                window.restore()
                await native.settle()
                #expect(window.events.isEmpty)
            }
        }

        @Test func aWindowWithoutTheButtonsOrHiddenIsNeitherMinimizedNorMaximized() async throws {
            let fixed = WindowConfiguration.normal.resizable(false).minimizable(false)
            try await withWindow(configuration: fixed) { window, native in
                window.show()
                await native.settle()
                window.events = []
                window.minimize()
                window.maximize()
                await native.settle()
                #expect(!IsIconic(native.handle))
                #expect(!IsZoomed(native.handle))
                #expect(window.events.isEmpty)
            }
            try await withWindow { window, native in
                window.minimize()
                window.maximize()
                await native.settle()
                #expect(!isShowing(native.handle))
                #expect(!window.isMinimized)
                #expect(!window.isMaximized)
                #expect(window.events.isEmpty)
            }
        }

        /// Whether a window covers the whole of its monitor, the taskbar's part too.
        private func coversMonitor(_ handle: HWND?) -> Bool {
            var monitor = MONITORINFO()
            monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
            var frame = RECT()
            guard GetMonitorInfoW(MonitorFromWindow(handle, DWORD(MONITOR_DEFAULTTONEAREST)), &monitor),
                  GetWindowRect(handle, &frame) else {
                return false
            }
            let area = monitor.rcMonitor
            return frame.left == area.left && frame.top == area.top && frame.right == area.right
                && frame.bottom == area.bottom
        }

        /// The events of `window` that say in what state it is.
        private func states(of window: EventWindow) -> [String] {
            window.events
                .filter { ["minimize", "maximize", "restore", "enterFullScreen", "exitFullScreen"].contains($0) }
        }

        @Test func fullScreenCoversTheMonitorAndGivesTheWindowBack() async throws {
            let limited = WindowConfiguration.normal.maximumSize(Size(width: 500, height: 400))
            for configuration in [.normal, .normal.frameless(true), limited] {
                try await withWindow(configuration: configuration) { window, native in
                    window.show()
                    await native.settle()
                    let frame = native.frame
                    let style = GetWindowLongPtrW(native.handle, GWL_STYLE)
                    window.events = []

                    window.enterFullScreen()
                    await native.settle()
                    #expect(window.isFullScreen)
                    #expect(window.isMaximized)
                    #expect(coversMonitor(native.handle))
                    #expect(native.contentSize == native.frame.size)
                    #expect(states(of: window) == ["maximize", "enterFullScreen"])

                    // Nothing changes its size or position meanwhile.
                    window.events = []
                    window.size = Size(width: 300, height: 200)
                    window.position = Point(x: 10, y: 10)
                    window.enterFullScreen()
                    await native.settle()
                    #expect(coversMonitor(native.handle))
                    #expect(window.events.isEmpty)

                    window.exitFullScreen()
                    await native.settle()
                    #expect(!window.isFullScreen)
                    #expect(!window.isMaximized)
                    #expect(native.frame == frame)
                    #expect(GetWindowLongPtrW(native.handle, GWL_STYLE) == style)
                    #expect(states(of: window) == ["restore", "exitFullScreen"])
                }
            }
        }

        @Test func aMaximizedWindowComesBackMaximizedFromFullScreen() async throws {
            try await withWindow { window, native in
                window.show()
                window.maximize()
                await native.settle()
                window.events = []

                window.enterFullScreen()
                await native.settle()
                #expect(coversMonitor(native.handle))
                #expect(states(of: window) == ["enterFullScreen"])

                // Minimizing doesn't take it out of full screen.
                window.minimize()
                await native.settle()
                #expect(window.isMinimized)
                #expect(window.isFullScreen)
                window.restore()
                await native.settle()
                #expect(window.isFullScreen)
                #expect(coversMonitor(native.handle))

                window.events = []
                window.restore()
                await native.settle()
                #expect(IsZoomed(native.handle))
                #expect(window.isMaximized)
                #expect(!window.isFullScreen)
                #expect(states(of: window) == ["exitFullScreen"])

                window.restore()
                await native.settle()
                #expect(isClose(native.contentSize.width, 400))
                #expect(isClose(native.contentSize.height, 300))
            }
        }

        @Test func aFixedOrHiddenWindowDoesNotEnterFullScreen() async throws {
            try await withWindow(configuration: .normal.resizable(false)) { window, native in
                window.show()
                window.enterFullScreen()
                await native.settle()
                #expect(!window.isFullScreen)
                #expect(!coversMonitor(native.handle))
            }
            try await withWindow { window, native in
                window.enterFullScreen()
                await native.settle()
                #expect(!window.isFullScreen)
                #expect(!isShowing(native.handle))
            }
        }

        @Test func focusIsReportedOnlyWhenItChanges() async throws {
            try await withWindow { window, native in
                SendMessageW(native.handle, UINT(WM_ACTIVATE), WPARAM(WA_ACTIVE), 0)
                SendMessageW(native.handle, UINT(WM_ACTIVATE), WPARAM(WA_CLICKACTIVE), 0)
                SendMessageW(native.handle, UINT(WM_ACTIVATE), WPARAM(WA_INACTIVE), 0)
                SendMessageW(native.handle, UINT(WM_ACTIVATE), WPARAM(WA_INACTIVE), 0)
                await native.settle()
                #expect(window.events == ["focus", "blur"])
            }
        }

        @Test func theCloseButtonAsksInsteadOfClosing() async throws {
            try await withWindow { window, native in
                #expect(SendMessageW(native.handle, UINT(WM_CLOSE), 0, 0) == 0)
                #expect(IsWindow(native.handle))
                #expect(window.isAttached)
                #expect(await wait { window.events == ["ask"] })
            }
        }

        @Test func changingScaleTakesTheSuggestedFrame() async throws {
            try await withWindow { _, native in
                var suggested = RECT(left: 40, top: 50, right: 640, bottom: 450)
                withUnsafeMutablePointer(to: &suggested) { pointer in
                    _ = SendMessageW(native.handle, UINT(WM_DPICHANGED), 0, LPARAM(Int(bitPattern: pointer)))
                }
                var frame = RECT()
                GetWindowRect(native.handle, &frame)
                #expect((frame.left, frame.top) == (40, 50))
                #expect((frame.right - frame.left, frame.bottom - frame.top) == (600, 400))
            }
        }

        /// Writes an icon file with a single image of 16 × 16 pixels, in a directory of its own, and gives its URL to
        /// `body`.
        private func withIconFile<Result>(_ body: (URL) async throws -> Result) async throws -> Result {
            func littleEndian(_ value: some FixedWidthInteger) -> [UInt8] {
                withUnsafeBytes(of: value.littleEndian) { Array($0) }
            }
            let pixels = 16 * 16 * 4
            let mask = 16 * 4
            var data: [UInt8] = []
            // The header of the file, and the entry of its only image, which starts after them.
            data += littleEndian(UInt16(0)) + littleEndian(UInt16(1)) + littleEndian(UInt16(1))
            data += [16, 16, 0, 0] + littleEndian(UInt16(1)) + littleEndian(UInt16(32))
            data += littleEndian(UInt32(40 + pixels + mask)) + littleEndian(UInt32(22))
            // The image: a bitmap whose height counts its mask too, opaque red pixels, and a mask that hides nothing.
            data += littleEndian(UInt32(40)) + littleEndian(Int32(16)) + littleEndian(Int32(32))
            data += littleEndian(UInt16(1)) + littleEndian(UInt16(32)) + [UInt8](repeating: 0, count: 24)
            data += Array(repeating: [0, 0, 255, 255], count: 16 * 16).flatMap(\.self)
            data += [UInt8](repeating: 0, count: mask)
            let directory = FileManager.default.temporaryDirectory.appending(path: "SwiftDuetIcon-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appending(path: "Icon.ico")
            try Data(data).write(to: file)
            return try await body(file)
        }

        /// The icon that a window shows: the big one, of the taskbar, or the small one, of the title bar.
        private func icon(of handle: HWND?, _ kind: Int32) -> LRESULT {
            SendMessageW(handle, UINT(WM_GETICON), WPARAM(kind), 0)
        }

        @Test func aWindowHasTheIconOfItsFile() async throws {
            try await withIconFile { file in
                try await withWindow(configuration: .normal.win32 { $0.icon = file }) { _, native in
                    #expect(icon(of: native.handle, ICON_BIG) != 0)
                    #expect(icon(of: native.handle, ICON_SMALL) != 0)
                }
            }
        }

        @Test func aWindowWithoutAnIconFileHasNone() async throws {
            try await withWindow { _, native in
                #expect(icon(of: native.handle, ICON_BIG) == 0)
            }
            try await withWindow(
                configuration: .normal
                    .win32 { $0.icon = URL(filePath: "C:/Nowhere/Missing.ico") }
            ) { _, native in
                #expect(IsWindow(native.handle))
                #expect(icon(of: native.handle, ICON_BIG) == 0)
            }
        }

        @Test func eachWindowCanHaveAnIconOfItsOwn() async throws {
            try await withIconFile { file in
                try await withWindow(configuration: .normal.win32 { $0.icon = file }) { _, first in
                    try await withWindow { _, second in
                        #expect(icon(of: first.handle, ICON_BIG) != 0)
                        #expect(icon(of: second.handle, ICON_BIG) == 0)
                    }
                }
            }
        }

        @Test func changingScaleReadsTheIconAgain() async throws {
            try await withIconFile { file in
                try await withWindow(configuration: .normal.win32 { $0.icon = file }) { _, native in
                    let before = icon(of: native.handle, ICON_BIG)
                    var suggested = RECT(left: 40, top: 50, right: 640, bottom: 450)
                    withUnsafeMutablePointer(to: &suggested) { pointer in
                        let scale = WPARAM(192) | WPARAM(192) << 16
                        _ = SendMessageW(native.handle, UINT(WM_DPICHANGED), scale, LPARAM(Int(bitPattern: pointer)))
                    }
                    let after = icon(of: native.handle, ICON_BIG)
                    #expect(after != 0)
                    #expect(after != before)
                }
            }
        }

        /// A PNG image of one pixel, which every size of icon is drawn from.
        private static let png = Data(
            base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        )!

        @Test func aWindowHasTheIconOfItsPNGBytes() async throws {
            try await withWindow(configuration: .normal.icon(png: Self.png)) { _, native in
                #expect(icon(of: native.handle, ICON_BIG) != 0)
                #expect(icon(of: native.handle, ICON_SMALL) != 0)
            }
        }

        @Test func bytesThatAreNotAPNGLeaveTheWindowWithoutAnIcon() async throws {
            let notAPNG = Data("This is not an image.".utf8)
            try await withWindow(configuration: .normal.icon(png: notAPNG)) { _, native in
                #expect(IsWindow(native.handle))
                #expect(icon(of: native.handle, ICON_BIG) == 0)
            }
        }

        @Test func theIconInBytesWinsOverTheFile() async throws {
            try await withIconFile { file in
                try await withWindow(
                    configuration: .normal.win32 { $0.icon = file }
                        .win32 { $0.pngIcon = Self.png }
                ) { _, native in
                    #expect(icon(of: native.handle, ICON_BIG) != 0)
                }
            }
        }

        @Test func changingScaleDrawsThePNGAgain() async throws {
            try await withWindow(configuration: .normal.icon(png: Self.png)) { _, native in
                let before = icon(of: native.handle, ICON_BIG)
                var suggested = RECT(left: 40, top: 50, right: 640, bottom: 450)
                withUnsafeMutablePointer(to: &suggested) { pointer in
                    let scale = WPARAM(192) | WPARAM(192) << 16
                    _ = SendMessageW(native.handle, UINT(WM_DPICHANGED), scale, LPARAM(Int(bitPattern: pointer)))
                }
                let after = icon(of: native.handle, ICON_BIG)
                #expect(after != 0)
                #expect(after != before)
            }
        }

        @Test func detachingDestroysTheWindowAndKeepsItsFrame() async throws {
            var handle: HWND?
            var kept: EventWindow?
            try await withWindow { window, native in
                handle = native.handle
                kept = window
                window.size = Size(width: 500, height: 350)
                await native.settle()
                window.events = []
            }
            #expect(!IsWindow(handle))
            let window = try #require(kept)
            #expect(!window.isAttached)
            #expect(window.events == ["close"])
            #expect(isClose(window.size.width, 500))
            #expect(isClose(window.size.height, 350))
        }

        // MARK: Configuration

        @Test func anOrdinaryWindowHasEveryButton() async throws {
            try await withWindow { _, native in
                #expect(has(WS_CAPTION, WS_SYSMENU, WS_MINIMIZEBOX, WS_MAXIMIZEBOX, WS_THICKFRAME, in: native.handle))
                #expect(!hasExtended(WS_EX_TOOLWINDOW, in: native.handle))
                #expect(GetWindow(native.handle, UINT(GW_OWNER)) == nil)
            }
        }

        @Test func modifiersRemoveButtons() async throws {
            let fixed = WindowConfiguration.normal.resizable(false).minimizable(false)
            try await withWindow(configuration: fixed) { _, native in
                #expect(has(WS_CAPTION, WS_SYSMENU, in: native.handle))
                #expect(!has(WS_THICKFRAME, in: native.handle))
                // Without a thick frame, the user can't maximize either.
                #expect(!has(WS_MAXIMIZEBOX, in: native.handle))
                #expect(!has(WS_MINIMIZEBOX, in: native.handle))
                #expect(isClose(native.contentSize.width, 400))
                #expect(isClose(native.contentSize.height, 300))
            }
            try await withWindow(configuration: fixed.closable(false)) { _, native in
                #expect(!has(WS_SYSMENU, in: native.handle))
            }
            try await withWindow(configuration: .normal.floating(true)) { _, native in
                #expect(hasExtended(WS_EX_TOPMOST, in: native.handle))
            }
        }

        @Test func theSystemDoesNotCloseAWindowThatTheUserCannot() async throws {
            try await withWindow(configuration: .normal.closable(false)) { _, native in
                let state = GetMenuState(GetSystemMenu(native.handle, false), UINT(SC_CLOSE), UINT(MF_BYCOMMAND))
                #expect(state & UINT(MF_GRAYED) != 0)
                #expect(SendMessageW(native.handle, UINT(WM_SYSCOMMAND), WPARAM(SC_CLOSE), 0) == 0)
                #expect(IsWindow(native.handle))
            }
        }

        @Test func thePageFillsAWindowWithoutAFrame() async throws {
            try await withWindow(
                size: Size(width: 60, height: 40),
                configuration: .normal.frameless(true)
            ) { window, native in
                #expect(isClose(native.contentSize.width, 60))
                #expect(isClose(native.contentSize.height, 40))
                #expect(native.frame.size == native.contentSize)
                #expect(isClose(native.position.x, 120))
                #expect(window.events.isEmpty)

                window.size = Size(width: 500, height: 350)
                await native.settle()
                #expect(window.events == ["resize 500x350"])
                #expect(native.frame.size == native.contentSize)
            }
        }

        @Test func aMaximizedWindowWithoutAFrameFillsTheVisibleArea() async throws {
            try await withWindow(configuration: .normal.frameless(true)) { window, native in
                window.show()
                await native.settle()
                ShowWindow(native.handle, SW_MAXIMIZE)
                #expect(isClose(native.contentSize.width, native.screenArea.size.width))
                #expect(isClose(native.contentSize.height, native.screenArea.size.height))
                ShowWindow(native.handle, SW_RESTORE)
                #expect(isClose(native.contentSize.width, 400))
                #expect(isClose(native.contentSize.height, 300))
            }
        }

        @Test func onlyWindowsWithoutAFrameThatCanBeResizedHaveEdges() async throws {
            /// The window with the edges of another.
            func edges(of handle: HWND?) -> HWND? {
                "SwiftDuet.ResizeBorder".withCString(encodedAs: UTF16.self) { FindWindowExW(handle, nil, $0, nil) }
            }
            try await withWindow { _, native in
                #expect(edges(of: native.handle) == nil)
            }
            try await withWindow(configuration: .normal.frameless(true).resizable(false)) { _, native in
                #expect(edges(of: native.handle) == nil)
            }
            try await withWindow(configuration: .normal.frameless(true)) { _, native in
                let border = try #require(edges(of: native.handle))
                var frame = RECT()
                GetWindowRect(native.handle, &frame)
                /// What the edges say is at a point of the window.
                func part(_ x: LONG, _ y: LONG) -> LRESULT {
                    let position = UInt32(UInt16(truncatingIfNeeded: x)) | UInt32(UInt16(truncatingIfNeeded: y)) << 16
                    return SendMessageW(border, UINT(WM_NCHITTEST), 0, LPARAM(position))
                }
                let middle = (x: (frame.left + frame.right) / 2, y: (frame.top + frame.bottom) / 2)
                #expect(part(frame.left + 1, middle.y) == LRESULT(HTLEFT))
                #expect(part(frame.right - 2, middle.y) == LRESULT(HTRIGHT))
                #expect(part(middle.x, frame.top + 1) == LRESULT(HTTOP))
                #expect(part(middle.x, frame.bottom - 2) == LRESULT(HTBOTTOM))
                #expect(part(frame.left + 1, frame.top + 1) == LRESULT(HTTOPLEFT))
                #expect(part(frame.right - 2, frame.bottom - 2) == LRESULT(HTBOTTOMRIGHT))
                #expect(part(middle.x, middle.y) == LRESULT(HTCLIENT))

                // There's a hole where the page is.
                let region = CreateRectRgn(0, 0, 0, 0)
                defer { DeleteObject(region) }
                GetWindowRgn(border, region)
                #expect(PtInRegion(region, 1, 100))
                #expect(!PtInRegion(region, 100, 100))
            }
        }

        @Test func theUserResizesWithinTheLimits() async throws {
            let limits = WindowConfiguration.normal
                .minimumSize(Size(width: 300, height: 200))
                .maximumSize(Size(width: 600, height: 500))
            try await withWindow(configuration: limits) { _, native in
                var information = MINMAXINFO()
                withUnsafeMutablePointer(to: &information) { pointer in
                    _ = SendMessageW(native.handle, UINT(WM_GETMINMAXINFO), 0, LPARAM(Int(bitPattern: pointer)))
                }
                let scale = Double(GetDpiForWindow(native.handle)) / 96
                let border = Size(
                    width: native.frame.size.width - native.contentSize.width,
                    height: native.frame.size.height - native.contentSize.height
                )
                #expect(isClose(Double(information.ptMinTrackSize.x) / scale, 300 + border.width))
                #expect(isClose(Double(information.ptMinTrackSize.y) / scale, 200 + border.height))
                #expect(isClose(Double(information.ptMaxTrackSize.x) / scale, 600 + border.width))
                #expect(isClose(Double(information.ptMaxTrackSize.y) / scale, 500 + border.height))

                // What the system would let the user do.
                SetWindowPos(native.handle, nil, 0, 0, 10, 10, UINT(SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE))
                #expect(isClose(native.contentSize.width, 300))
                #expect(isClose(native.contentSize.height, 200))
            }
        }

        @Test func closingAnOwnerClosesItsToolWindowsFirst() async throws {
            Session.prepare()
            let owner = EventWindow(page: LiteralPage(html: ""), size: Size(width: 300, height: 200))
            let tool = EventWindow(
                page: LiteralPage(html: ""),
                size: Size(width: 100, height: 100),
                configuration: .tool(owner: owner).closable(false).resizable(false)
            )
            Desktop.shared.attach(owner)
            Desktop.shared.attach(tool)
            let native = try #require(tool.native)
            let handle = native.handle
            #expect(GetWindow(handle, UINT(GW_OWNER)) == owner.native?.handle)
            #expect(hasExtended(WS_EX_TOOLWINDOW, in: handle))
            #expect(!has(WS_SYSMENU, in: handle))
            #expect(isClose(native.contentSize.width, 100))

            owner.close()
            #expect(tool.events.last == "close")
            #expect(!tool.isAttached)
            #expect(!owner.isAttached)
            #expect(!IsWindow(handle))
            #expect(!Desktop.shared.windows.contains { $0 === tool || $0 === owner })
        }

        @Test func anOwnedWindowCanAskForAttentionUntilItsOwnerCloses() async throws {
            Session.prepare()
            let owner = EventWindow(page: LiteralPage(html: ""), size: Size(width: 300, height: 200))
            let tool = EventWindow(
                page: LiteralPage(html: ""),
                size: Size(width: 100, height: 100),
                configuration: .tool(owner: owner)
            )
            Desktop.shared.attach(owner)
            Desktop.shared.attach(tool)
            owner.show()
            tool.show()
            let native = try #require(tool.native)

            // Flashing the owner's button and the tool window's title bar, again, and stopping.
            tool.requestAttention(.critical)
            tool.requestAttention(.informational)
            tool.cancelAttentionRequest()
            tool.requestAttention(.critical)
            owner.requestAttention()
            await native.settle()

            // The tool window closes first, and stops its owner's button, which still exists.
            owner.close()
            #expect(!tool.isAttached)
            #expect(!owner.isAttached)
        }

        @Test func toolWindowsOfTheApplicationOutliveTheOtherWindows() async throws {
            Session.prepare()
            let document = EventWindow(page: LiteralPage(html: ""), size: Size(width: 300, height: 200))
            let tool = EventWindow(
                page: LiteralPage(html: ""),
                size: Size(width: 100, height: 100),
                configuration: .tool.closable(false).resizable(false)
            )
            Desktop.shared.attach(document)
            Desktop.shared.attach(tool)
            defer { tool.close() }
            let native = try #require(tool.native)
            let handle = native.handle
            #expect(hasExtended(WS_EX_TOOLWINDOW, in: handle))

            document.close()
            await native.settle()
            #expect(tool.isAttached)
            #expect(IsWindow(handle))
            #expect(!tool.events.contains("close"))
        }

        // MARK: Windows that follow the active one

        /// Win32's handle of a layer's window.
        private func handle(of window: LayerWindow) -> HWND? {
            window.handle
        }

        /// The owner of a window.
        private func owner(of handle: HWND?) -> HWND? {
            GetWindow(handle, UINT(GW_OWNER))
        }

        /// Tells a window that it was activated, as the system does.
        private func activate(_ handle: HWND?) {
            SendMessageW(handle, UINT(WM_ACTIVATE), WPARAM(WA_ACTIVE), 0)
        }

        /// Creates a shown window, which a window that follows the active one can follow.
        private func makeShownWindow() throws -> LayerWindow {
            let window = try LayerWindow()
            // Shown before the messages that the tests send.
            window.show()
            return window
        }

        /// Creates a shown tool window that follows the active window.
        private func makeFollower() throws -> LayerWindow {
            let window = try LayerWindow {
                $0.isToolWindow = true
                $0.followsActiveWindow = true
            }
            window.show()
            return window
        }

        @Test func aWindowThatFollowsTheActiveOneChangesOwnerAndOutlivesIt() throws {
            let first = try makeShownWindow()
            let second = try makeShownWindow()
            let (firstHandle, secondHandle) = (handle(of: first), handle(of: second))
            activate(firstHandle)
            let follower = try makeFollower()
            let followerHandle = handle(of: follower)
            defer { follower.close() }
            // It starts with the window activated last, and a tool window doesn't count.
            #expect(owner(of: followerHandle) == firstHandle)
            activate(followerHandle)
            #expect(owner(of: followerHandle) == firstHandle)

            activate(secondHandle)
            #expect(owner(of: followerHandle) == secondHandle)

            // When its owner closes, it goes to the window activated before.
            second.close()
            follower.settle()
            #expect(IsWindow(followerHandle))
            #expect(owner(of: followerHandle) == firstHandle)

            first.close()
            follower.settle()
            #expect(IsWindow(followerHandle))
            #expect(owner(of: followerHandle) == nil)
        }

        @Test func aWindowHiddenWithItsMinimizedOwnerReappearsWithTheNext() throws {
            let first = try makeShownWindow()
            defer { first.close() }
            let firstHandle = handle(of: first)
            activate(firstHandle)
            let follower = try makeFollower()
            let followerHandle = handle(of: follower)
            defer { follower.close() }
            #expect(owner(of: followerHandle) == firstHandle)

            ShowWindow(firstHandle, SW_MINIMIZE)
            follower.settle()
            #expect(!isShowing(followerHandle))

            // Created only now, because Windows may activate another window of the app when it minimizes the first.
            let second = try makeShownWindow()
            defer { second.close() }
            let secondHandle = handle(of: second)
            activate(secondHandle)
            #expect(owner(of: followerHandle) == secondHandle)
            #expect(isShowing(followerHandle))
        }

        @Test func aWindowThatFollowsTheActiveOnePrefersAnOwnerThatIsNotMinimized() throws {
            let first = try makeShownWindow()
            let second = try makeShownWindow()
            let third = try makeShownWindow()
            let (firstHandle, secondHandle, thirdHandle) = (handle(of: first), handle(of: second), handle(of: third))
            activate(firstHandle)
            activate(secondHandle)
            activate(thirdHandle)
            let follower = try makeFollower()
            let followerHandle = handle(of: follower)
            defer { follower.close() }
            #expect(owner(of: followerHandle) == thirdHandle)

            // The second was activated after the first, but it's minimized.
            ShowWindow(secondHandle, SW_SHOWMINNOACTIVE)
            third.close()
            follower.settle()
            #expect(owner(of: followerHandle) == firstHandle)
            #expect(isShowing(followerHandle))

            // With only a minimized window left, it goes to that one, and hides with it until it's restored.
            first.close()
            follower.settle()
            #expect(owner(of: followerHandle) == secondHandle)
            #expect(!isShowing(followerHandle))
            ShowWindow(secondHandle, SW_SHOWNOACTIVATE)
            follower.settle()
            #expect(isShowing(followerHandle))
            second.close()
        }

        @Test func aWindowWithAnOwnerDoesNotFollowTheActiveOne() throws {
            let first = try makeShownWindow()
            let second = try makeShownWindow()
            defer {
                first.close()
                second.close()
            }
            let owned = try LayerWindow {
                $0.isToolWindow = true
                $0.owner = first.pointer
                $0.followsActiveWindow = true
            }
            defer { owned.close() }
            activate(handle(of: second))
            #expect(owner(of: handle(of: owned)) == handle(of: first))
        }
    }
}
