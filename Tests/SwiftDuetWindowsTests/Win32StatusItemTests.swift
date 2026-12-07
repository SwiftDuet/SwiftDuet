@testable import SwiftDuet
import Foundation
import Testing
import WinSDK

extension WindowsTests {
    /// The status items in the notification area, and their windows beside their icons.
    @MainActor
    @Suite(.serialized)
    struct Win32StatusItemTests {
        /// The bytes of a PNG image of one transparent pixel.
        private static let onePixelPNG = Data([
            0x89,
            0x50,
            0x4E,
            0x47,
            0x0D,
            0x0A,
            0x1A,
            0x0A,
            0x00,
            0x00,
            0x00,
            0x0D,
            0x49,
            0x48,
            0x44,
            0x52,
            0x00,
            0x00,
            0x00,
            0x01,
            0x00,
            0x00,
            0x00,
            0x01,
            0x08,
            0x06,
            0x00,
            0x00,
            0x00,
            0x1F,
            0x15,
            0xC4,
            0x89,
            0x00,
            0x00,
            0x00,
            0x0A,
            0x49,
            0x44,
            0x41,
            0x54,
            0x78,
            0x9C,
            0x63,
            0x00,
            0x01,
            0x00,
            0x00,
            0x05,
            0x00,
            0x01,
            0x0D,
            0x0A,
            0x2D,
            0xB4,
            0x00,
            0x00,
            0x00,
            0x00,
            0x49,
            0x45,
            0x4E,
            0x44,
            0xAE,
            0x42,
            0x60,
            0x82,
        ])

        /// A window of a status item's.
        private final class PanelWindow: Window {
            init() {
                super.init(title: "Panel", size: Size(width: 240, height: 120))
            }

            override var page: any Page {
                LiteralPage(html: "<!doctype html><p>panel</p>")
            }
        }

        /// A status item with a window and a menu.
        private final class PanelItem: StatusItem {
            let panel = PanelWindow()

            override var icon: StatusItemIcon {
                .png(Win32StatusItemTests.onePixelPNG)
            }

            override var toolTip: String? {
                "SwiftDuet's tests"
            }

            override var window: Window? {
                panel
            }

            override var menu: Menu? {
                Menu { MenuItem.quit }
            }
        }

        /// Whether a window has all the given extended styles.
        private func hasExtended(_ styles: Int32..., in handle: HWND?) -> Bool {
            styles.allSatisfy { GetWindowLongPtrW(handle, GWL_EXSTYLE) & LONG_PTR($0) == LONG_PTR($0) }
        }

        /// Whether a window is marked as visible.
        private func isShowing(_ handle: HWND?) -> Bool {
            GetWindowLongPtrW(handle, GWL_STYLE) & LONG_PTR(WS_VISIBLE) != 0
        }

        @Test func theWindowIsAttachedHiddenAndShownBesideTheIcon() async throws {
            Session.prepare()
            let item = PanelItem()
            Desktop.shared.attach(item)
            defer {
                Desktop.shared.detach(item)
            }
            let native = try #require(item.panel.native)
            await native.settle()
            let handle = try #require(native.handle)
            // Without a frame or a button in the taskbar, above the other windows.
            #expect(hasExtended(WS_EX_TOOLWINDOW, WS_EX_TOPMOST, in: handle))
            #expect(GetWindowLongPtrW(handle, GWL_STYLE) & LONG_PTR(WS_THICKFRAME) == 0)
            #expect(!isShowing(handle))
            #expect(!item.panel.isVisible)

            item.toggleWindow()
            await native.settle()
            #expect(item.panel.isVisible)
            #expect(isShowing(handle))
            // Within the area that the taskbar leaves.
            let frame = native.frame
            let area = native.screenArea
            #expect(frame.origin.x >= area.origin.x - 1)
            #expect(frame.origin.y >= area.origin.y - 1)
            #expect(frame.origin.x + frame.size.width <= area.origin.x + area.size.width + 1)
            #expect(frame.origin.y + frame.size.height <= area.origin.y + area.size.height + 1)

            item.toggleWindow()
            await native.settle()
            #expect(!item.panel.isVisible)
            #expect(!isShowing(handle))
        }

        @Test func detachingTheItemClosesItsWindow() async throws {
            Session.prepare()
            let item = PanelItem()
            Desktop.shared.attach(item)
            #expect(item.panel.isAttached)
            Desktop.shared.detach(item)
            #expect(!item.isAttached)
            #expect(!item.panel.isAttached)
        }
    }
}
