@testable import SwiftDuet
import CGTK
import Foundation
import Testing

extension ScreenTests {
    /// Checks what GTK's windows are like, and what happens to them, in windows that aren't shown.
    @MainActor
    @Suite(.serialized, .enabled(if: Session.hasScreen, "GTK needs a display"))
    struct GTKWindowTests {
        /// Attaches a window with `configuration`, passes it to `body`, and closes it.
        private func withWindow(
            configuration: WindowConfiguration = .normal,
            _ body: (PageWindow, NativeWindow) async throws -> Void
        ) async throws {
            Session.prepare()
            let window = PageWindow(
                page: LiteralPage(html: "<!doctype html><p>window"),
                size: Size(width: 320, height: 200),
                configuration: configuration
            )
            Desktop.shared.attach(window)
            defer { window.close() }
            try await body(window, #require(window.native))
        }

        /// What GTK says about a window, on its thread.
        private struct Properties: Equatable {
            var isResizable: Bool
            var isDeletable: Bool
            var isDecorated: Bool
            var isTransparent: Bool
        }

        /// What GTK says about a native window.
        private func properties(of native: NativeWindow) -> Properties {
            let window = native.window
            return GTKThread.sync {
                let gtkWindow = window.window
                let widget: UnsafeMutablePointer<GtkWidget> = gObject(gtkWindow)
                return Properties(
                    isResizable: gtk_window_get_resizable(gtkWindow) != 0,
                    isDeletable: gtk_window_get_deletable(gtkWindow) != 0,
                    isDecorated: gtk_window_get_decorated(gtkWindow) != 0,
                    isTransparent: gtk_widget_has_css_class(widget, "swiftduet-transparent") != 0
                )
            }
        }

        /// GLib's program name, which GTK gives the windows as their class and `app_id`, is the executable's name,
        /// which desktops match with the `.desktop` file's `StartupWMClass`.
        @Test func theProgramNameIsTheExecutablesName() throws {
            Session.prepare()
            let name = try #require(GTKThread.executableName)
            let programName = GTKThread.sync { g_get_prgname().map { String(cString: $0) } }
            #expect(programName == name)
        }

        @Test func anOrdinaryWindowHasEverything() async throws {
            try await withWindow { _, native in
                #expect(properties(of: native) == Properties(
                    isResizable: true,
                    isDeletable: true,
                    isDecorated: true,
                    isTransparent: false
                ))
            }
        }

        @Test func theModifiersReachGTK() async throws {
            let configuration = WindowConfiguration.normal
                .resizable(false)
                .closable(false)
                .frameless(true)
                .transparent(true)
            try await withWindow(configuration: configuration) { _, native in
                #expect(properties(of: native) == Properties(
                    isResizable: false,
                    isDeletable: false,
                    isDecorated: false,
                    isTransparent: true
                ))
            }
        }

        // MARK: Edges

        /// The cursor of the edge at a point of a window of 320 × 200 points, or `nil` if there's no edge there.
        private func cursor(_ x: Double, _ y: Double) -> String? {
            GTKResizeEdges.edge(at: Point(x: x, y: y), in: Size(width: 320, height: 200))
                .map(GTKResizeEdges.cursorName(for:))
        }

        @Test func edgesAreFivePointsWideAndCornersTwiceAsLong() {
            #expect(cursor(160, 4) == "n-resize")
            #expect(cursor(160, 196) == "s-resize")
            #expect(cursor(4, 100) == "w-resize")
            #expect(cursor(316, 100) == "e-resize")
            #expect(cursor(9, 1) == "nw-resize")
            #expect(cursor(1, 9) == "nw-resize")
            #expect(cursor(311, 1) == "ne-resize")
            #expect(cursor(1, 191) == "sw-resize")
            #expect(cursor(319, 199) == "se-resize")
            #expect(cursor(11, 1) == "n-resize")
            // Inside, even by a corner, the page has the mouse.
            #expect(cursor(6, 6) == nil)
            #expect(cursor(160, 100) == nil)
        }

        /// Whether the widget that takes the mouse at a point of a window is one of its edges.
        private func isEdge(_ x: Double, _ y: Double, of native: NativeWindow) -> Bool {
            let window = native.window
            return GTKThread.sync {
                guard let picked = gtk_widget_pick(window.overlay, x, y, GTK_PICK_DEFAULT) else {
                    return false
                }
                return window.edges?.strips.contains(picked) ?? false
            }
        }

        @Test func aResizableWindowWithoutAFrameHasEdgesInFrontOfThePage() async throws {
            try await withWindow(configuration: .normal.frameless(true)) { window, native in
                window.show()
                try #require(await wait { isEdge(1, 100, of: native) })
                let size = window.size
                #expect(isEdge(size.width - 1, size.height / 2, of: native))
                #expect(isEdge(size.width / 2, 1, of: native))
                #expect(isEdge(size.width / 2, size.height - 1, of: native))
                #expect(!isEdge(size.width / 2, size.height / 2, of: native))
                #expect(!isEdge(7, 7, of: native))

                // A native view over the whole page stays below the edges.
                let overlay = GTKOverlay { _ in
                }
                overlay.setFrame(x: 0, y: 0, width: size.width, height: size.height)
                window.addOverlay(overlay)
                let host = overlay.host
                let gtkWindow = native.window
                #expect(await wait {
                    GTKThread.sync {
                        gtk_widget_pick(gtkWindow.overlay, 160, 100, GTK_PICK_DEFAULT) == host.widget
                    }
                })
                #expect(isEdge(1, 100, of: native))

                // A maximised window has no edges.
                window.maximize()
                #expect(await wait { !isEdge(1, 100, of: native) })
                window.restore()
                #expect(await wait { isEdge(1, 100, of: native) })
            }
        }

        @Test func otherWindowsHaveNoEdgesOfSwiftDuets() async throws {
            for configuration in [WindowConfiguration.normal, .normal.frameless(true).resizable(false)] {
                try await withWindow(configuration: configuration) { _, native in
                    let window = native.window
                    #expect(GTKThread.sync { window.edges == nil })
                }
            }
        }

        @Test func aWindowEntersAndLeavesFullScreen() async throws {
            try await withWindow(configuration: .normal.frameless(true)) { window, native in
                window.show()
                try #require(await wait { isEdge(1, 100, of: native) })

                window.enterFullScreen()
                #expect(await wait { window.isFullScreen })
                #expect(window.isMaximized)
                #expect(await wait { !isEdge(1, 100, of: native) })

                window.exitFullScreen()
                #expect(await wait { !window.isFullScreen })
                #expect(!window.isMaximized)
                #expect(await wait { isEdge(1, 100, of: native) })

                // Leaving before the compositor answers still leaves.
                window.enterFullScreen()
                window.exitFullScreen()
                let gtkWindow = native.window
                #expect(await wait { GTKThread.sync { gtk_window_is_fullscreen(gtkWindow.window) == 0 } })
            }
        }

        @Test func aToolWindowIsTransientForItsOwner() async throws {
            try await withWindow { owner, ownerNative in
                let tool = PageWindow(
                    page: LiteralPage(html: "<!doctype html><p>tool"),
                    size: Size(width: 200, height: 100),
                    configuration: .tool(owner: owner)
                )
                Desktop.shared.attach(tool)
                defer { tool.close() }
                let toolWindow = try #require(tool.native).window
                let ownerWindow = ownerNative.window
                let isTransient = GTKThread.sync {
                    gtk_window_get_transient_for(toolWindow.window) == ownerWindow.window
                }
                #expect(isTransient)
            }
        }

        @Test func activatingAHiddenWindowShowsIt() async throws {
            try await withWindow { window, native in
                let gtkWindow = native.window
                let isVisible = {
                    GTKThread.sync {
                        let widget: UnsafeMutablePointer<GtkWidget> = gObject(gtkWindow.window)
                        return gtk_widget_get_visible(widget) != 0
                    }
                }
                #expect(!isVisible())
                window.activate()
                #expect(await wait { isVisible() })
                #expect(native.isShown)
            }
        }

        @Test func waylandIsRecognised() {
            Session.prepare()
            let environment = ProcessInfo.processInfo.environment
            let expectsWayland = environment["WAYLAND_DISPLAY"] != nil && environment["GDK_BACKEND"] != "x11"
            #expect(GTKThread.sync { GTKWindow.isWayland } == expectsWayland)
        }

        @Test func theUserCantCloseAWindowThatIsntClosable() async throws {
            try await withWindow(configuration: .normal.closable(false)) { window, native in
                let gtkWindow = native.window
                GTKThread.post {
                    gtk_window_close(gtkWindow.window)
                }
                _ = await wait(atMost: .milliseconds(500)) { false }
                #expect(window.isAttached)
            }
        }

        /// A PNG image of one pixel.
        private nonisolated static let png = Data(
            base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        )!

        @Test func aPNGImageBecomesATextureOfGDKs() throws {
            let size = GTKThread.sync { () -> Int32? in
                guard let texture = GTKWindow.texture(fromPNG: Self.png) else {
                    return nil
                }
                defer { g_object_unref(UnsafeMutableRawPointer(texture)) }
                return gdk_texture_get_width(texture)
            }
            #expect(size == 1)
            // Not a PNG image, and a PNG image's signature without the image.
            let notPNG = GTKThread.sync { GTKWindow.texture(fromPNG: Data("GIF89a".utf8)) == nil }
            #expect(notPNG)
            let truncated = GTKThread.sync { GTKWindow.texture(fromPNG: Self.png.prefix(16)) == nil }
            #expect(truncated)
        }

        @Test func windowsWithAnIconOrBytesThatArentOneAreAttached() async throws {
            try await withWindow(configuration: .normal.icon(png: Self.png)) { window, _ in
                #expect(window.isAttached)
            }
            try await withWindow(configuration: .normal.icon(png: Data("not a PNG".utf8))) { window, _ in
                #expect(window.isAttached)
            }
        }

        @Test func scriptsDoNotMoveTheWindow() async throws {
            Session.prepare()
            let html = """
            <!doctype html>
            <header data-be-drag><h1 id="title">Title</h1></header>
            <script>
              be.ready.then(() => {
                const press = new MouseEvent("mousedown", { bubbles: true, cancelable: true, button: 0, detail: 1 });
                document.getElementById("title").dispatchEvent(press);
                const double = new MouseEvent("mousedown", { bubbles: true, cancelable: true, button: 0, detail: 2 });
                document.getElementById("title").dispatchEvent(double);
                be.invoke("report", { text: "pressed" });
              });
            </script>
            """
            let window = PageWindow(page: LiteralPage(html: html), size: Size(width: 320, height: 200))
            // The page's script is inline.
            window.contentSecurityPolicy = nil
            Desktop.shared.attach(window)
            defer { window.close() }
            #expect(await wait { window.reports == ["pressed"] })
            let native = try #require(window.native)
            // Without a real press, neither a move nor a double click happens.
            let gtkWindow = native.window
            let isMaximized = GTKThread.sync { gtk_window_is_maximized(gtkWindow.window) != 0 }
            #expect(!isMaximized)
        }
    }
}
