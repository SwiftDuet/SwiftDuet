@testable import SwiftDuet
import Foundation
import Testing
import WinSDK

extension WindowsTests {
    /// The menu bars of real, hidden Win32 windows.
    @MainActor
    @Suite(.serialized)
    struct Win32MenuTests {
        /// A window whose menu bar follows its state, and that writes down what its items do.
        private final class MenuWindow: Window {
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

            var isModified = false
            var isEditDisabled = false
            var hasMenuBar = true
            var chosen: [String] = []

            override var menuBar: MenuBar? {
                guard hasMenuBar else {
                    return nil
                }
                return MenuBar {
                    Menu("&File") {
                        MenuItem("&Save", shortcut: KeyboardShortcut("s", modifiers: [.command, .shift])) {
                            self.chosen.append("save")
                        }
                        .enabled(isModified)
                        MenuItem("&Reload", shortcut: KeyboardShortcut(.function(5), modifiers: [])) {
                            self.chosen.append("reload")
                        }
                        .checked(isModified)
                        MenuItem.separator
                        MenuItem.quit
                    }
                    Menu.edit
                        .enabled(!isEditDisabled)
                    Menu.window
                }
            }
        }

        /// A delegate that gives the application a menu bar.
        private final class MenuDelegate: DesktopDelegate {
            var menuBar: MenuBar? {
                MenuBar {
                    Menu("&Application") {
                        MenuItem("&About") {
                        }
                    }
                }
            }
        }

        /// Attaches a window, gives it and its native window to `body`, and detaches it.
        private func withWindow(
            configuration: WindowConfiguration = .normal,
            _ body: (MenuWindow, NativeWindow) async throws -> Void
        ) async throws {
            Session.prepare()
            let window = MenuWindow(
                page: LiteralPage(html: ""),
                size: Size(width: 400, height: 300),
                position: .point(Point(x: 120, y: 90)),
                configuration: configuration
            )
            Desktop.shared.attach(window)
            defer { Desktop.shared.detach(window) }
            let native = try #require(window.native)
            await native.settle()
            try await body(window, native)
        }

        /// The text of an item of a menu.
        private func text(of menu: HMENU?, at position: Int32) -> String {
            var buffer = [WCHAR](repeating: 0, count: 256)
            let length = GetMenuStringW(menu, UINT(position), &buffer, Int32(buffer.count), UINT(MF_BYPOSITION))
            return .init(decoding: buffer.prefix(Int(length)), as: UTF16.self)
        }

        /// The state of an item of a menu, such as `MF_GRAYED`.
        private func state(of menu: HMENU?, at position: Int32) -> UINT {
            GetMenuState(menu, UINT(position), UINT(MF_BYPOSITION))
        }

        /// Whether two lengths differ by a point at most, which rounding to whole pixels can cause.
        private func isClose(_ first: Double, _ second: Double) -> Bool {
            abs(first - second) <= 1
        }

        @Test func theMenuBarHasTheItemsTheirShortcutsAndStates() async throws {
            try await withWindow { _, native in
                let bar = GetMenu(native.handle)
                #expect(bar != nil)
                // The Window menu is macOS's.
                #expect(GetMenuItemCount(bar) == 2)
                #expect(text(of: bar, at: 0) == "&File")
                #expect(text(of: bar, at: 1) == "&Edit")
                let file = GetSubMenu(bar, 0)
                #expect(GetMenuItemCount(file) == 4)
                #expect(text(of: file, at: 0) == "&Save\tCtrl+Shift+S")
                #expect(text(of: file, at: 1) == "&Reload\tF5")
                #expect(state(of: file, at: 0) & UINT(MF_GRAYED) != 0)
                #expect(state(of: file, at: 1) & UINT(MF_CHECKED) == 0)
                #expect(state(of: file, at: 2) & UINT(MF_SEPARATOR) != 0)
                #expect(text(of: file, at: 3) == "E&xit")
                let edit = GetSubMenu(bar, 1)
                #expect(text(of: edit, at: 0) == "&Undo\tCtrl+Z")
                #expect(text(of: edit, at: 1) == "&Redo\tCtrl+Y")
                #expect(text(of: edit, at: 3) == "Cu&t\tCtrl+X")
                // The content area doesn't lose the menu bar's height.
                #expect(isClose(native.contentSize.height, 300))
            }
        }

        @Test func updatesFollowTheStateAndKeepTheContentSize() async throws {
            try await withWindow { window, native in
                window.isModified = true
                window.updateMenuBar()
                await native.settle()
                let file = GetSubMenu(GetMenu(native.handle), 0)
                #expect(state(of: file, at: 0) & UINT(MF_GRAYED) == 0)
                #expect(state(of: file, at: 1) & UINT(MF_CHECKED) != 0)

                window.hasMenuBar = false
                window.updateMenuBar()
                await native.settle()
                #expect(GetMenu(native.handle) == nil)
                #expect(isClose(native.contentSize.width, 400))
                #expect(isClose(native.contentSize.height, 300))

                window.hasMenuBar = true
                window.updateMenuBar()
                await native.settle()
                #expect(GetMenu(native.handle) != nil)
                #expect(isClose(native.contentSize.height, 300))
            }
        }

        @Test func disabledMenusAreGrayed() async throws {
            try await withWindow { window, native in
                window.isModified = true
                window.isEditDisabled = true
                window.updateMenuBar()
                await native.settle()
                let bar = GetMenu(native.handle)
                #expect(state(of: bar, at: 1) & UINT(MF_GRAYED) != 0)
                // Their items are disabled too, so that their shortcuts don't work.
                #expect(state(of: GetSubMenu(bar, 1), at: 0) & UINT(MF_GRAYED) != 0)
                #expect(state(of: bar, at: 0) & UINT(MF_GRAYED) == 0)
            }
        }

        @Test func choosingAnItemRunsItsAction() async throws {
            try await withWindow { window, native in
                window.isModified = true
                window.updateMenuBar()
                await native.settle()
                let file = GetSubMenu(GetMenu(native.handle), 0)
                let save = GetMenuItemID(file, 0)
                PostMessageW(native.handle, UINT(WM_COMMAND), WPARAM(save), 0)
                #expect(await wait { window.chosen == ["save"] })

                // A choice of an item that is no longer there does nothing.
                window.hasMenuBar = false
                window.updateMenuBar()
                await native.settle()
                PostMessageW(native.handle, UINT(WM_COMMAND), WPARAM(save), 0)
                await native.settle()
                #expect(window.chosen == ["save"])
            }
        }

        @Test func shortcutsChooseTheirItems() async throws {
            try await withWindow { window, native in
                PostMessageW(native.handle, UINT(WM_KEYDOWN), WPARAM(VK_F5), 0)
                #expect(await wait { window.chosen == ["reload"] })
            }
        }

        @Test func windowsWithoutAFrameKeepOnlyTheShortcuts() async throws {
            try await withWindow(configuration: .normal.frameless(true)) { window, native in
                #expect(GetMenu(native.handle) == nil)
                PostMessageW(native.handle, UINT(WM_KEYDOWN), WPARAM(VK_F5), 0)
                #expect(await wait { window.chosen == ["reload"] })
            }
        }

        @Test func theApplicationsMenuBarIsOnlyInTheFirstWindow() async throws {
            Session.prepare()
            Desktop.shared.delegate = MenuDelegate()
            Desktop.shared.updateMenuBar()
            defer {
                Desktop.shared.delegate = nil
                Desktop.shared.updateMenuBar()
            }
            let first = MenuWindow(page: LiteralPage(html: ""), size: Size(width: 300, height: 200))
            first.hasMenuBar = false
            let second = MenuWindow(page: LiteralPage(html: ""), size: Size(width: 300, height: 200))
            second.hasMenuBar = false
            let own = MenuWindow(page: LiteralPage(html: ""), size: Size(width: 300, height: 200))
            Desktop.shared.attach(first)
            Desktop.shared.attach(second)
            defer {
                Desktop.shared.detach(second)
                Desktop.shared.detach(first)
            }
            let firstNative = try #require(first.native)
            let secondNative = try #require(second.native)
            await firstNative.settle()
            await secondNative.settle()
            #expect(text(of: GetMenu(firstNative.handle), at: 0) == "&Application")
            #expect(GetMenu(secondNative.handle) == nil)

            // When the first window closes, the others don't take its menu bar.
            first.close()
            Desktop.shared.attach(own)
            defer { Desktop.shared.detach(own) }
            let ownNative = try #require(own.native)
            await secondNative.settle()
            await ownNative.settle()
            #expect(GetMenu(secondNative.handle) == nil)
            #expect(text(of: GetMenu(ownNative.handle), at: 0) == "&File")

            // It shows it again when it's attached again.
            Desktop.shared.attach(first)
            let again = try #require(first.native)
            await again.settle()
            #expect(text(of: GetMenu(again.handle), at: 0) == "&Application")
        }
    }
}
