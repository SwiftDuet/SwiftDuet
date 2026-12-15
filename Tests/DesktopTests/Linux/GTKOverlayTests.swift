@testable import SwiftDuet
import CGTK
import Foundation
import Synchronization
import Testing

extension ScreenTests {
    /// Uses real GTK windows, shown when the tests need GTK to lay them out.
    @MainActor
    @Suite(.serialized, .enabled(if: Session.hasScreen, "GTK needs a display"))
    struct GTKOverlayTests {
        /// What the closures of an overlay write down, on GTK's thread.
        private final class Journal: Sendable {
            /// Whether each fill ran on GTK's thread.
            let fills = Mutex<[Bool]>([])
            /// Whether each closure given to `perform(_:)` ran on GTK's thread with the host.
            let performed = Mutex<[Bool]>([])
        }

        /// Attaches a window, gives it and its native window to `body`, and closes it.
        private func withWindow(
            shown: Bool = false,
            bar: MenuBar? = nil,
            _ body: (MenuWindow, NativeWindow) async throws -> Void
        ) async throws {
            Session.prepare()
            let window = MenuWindow(page: LiteralPage(html: "<!doctype html>"), size: Size(width: 400, height: 300))
            window.bar = bar
            Desktop.shared.attach(window)
            if shown {
                window.show()
            }
            defer { window.close() }
            try await body(window, #require(window.native))
        }

        /// An overlay that fills its host with nothing.
        private func emptyOverlay() -> GTKOverlay {
            GTKOverlay { _ in
            }
        }

        /// An overlay with a text field as large as its host.
        private func overlayWithTextField() -> GTKOverlay {
            GTKOverlay { host in
                gtk_box_append(UnsafeMutablePointer(host), gtk_entry_new())
            }
        }

        /// The address of an overlay's host, or `nil` if it has none, asked on GTK's thread.
        private func address(of overlay: GTKOverlay) -> Int? {
            let host = overlay.host
            return GTKThread.sync { host.widget.map { Int(bitPattern: $0) } }
        }

        /// The addresses of the children of a window's `GtkOverlay` that come after the column, from the bottom up.
        private func children(of native: NativeWindow) -> [Int] {
            let window = native.window
            return GTKThread.sync {
                var children: [Int] = []
                var child = gtk_widget_get_first_child(window.overlay).flatMap { gtk_widget_get_next_sibling($0) }
                while let widget = child {
                    children.append(Int(bitPattern: widget))
                    child = gtk_widget_get_next_sibling(widget)
                }
                return children
            }
        }

        /// The rectangle of an overlay's host, as `[x, y, width, height]`, measured from the top-left corner of the
        /// webview, or of the window's `GtkOverlay`, or `nil` if it isn't laid out.
        private func bounds(of overlay: GTKOverlay, in native: NativeWindow, fromWebView: Bool = true) -> [Double]? {
            let host = overlay.host
            let window = native.window
            return GTKThread.sync {
                guard let widget = host.widget, gtk_widget_get_visible(widget) != 0 else {
                    return nil
                }
                var rect = graphene_rect_t()
                let reference = fromWebView ? window.content : window.overlay
                guard gtk_widget_compute_bounds(widget, reference, &rect) != 0 else {
                    return nil
                }
                return [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height].map(Double.init)
            }
        }

        // MARK: The host

        @Test func theHostIsAChildOfTheWindowMadeAndFilledOnceOnGTKsThread() async throws {
            try await withWindow { window, native in
                let journal = Journal()
                let overlay = GTKOverlay { _ in
                    journal.fills.withLock { $0.append(GTKThread.isCurrent) }
                }
                // Before it's added, it has no host to work with.
                overlay.perform { _ in
                    journal.performed.withLock { $0.append(false) }
                }
                #expect(address(of: overlay) == nil)
                window.addOverlay(overlay)
                let host = try #require(address(of: overlay))
                #expect(children(of: native) == [host])
                let parent = GTKThread.sync { [window = native.window] in
                    overlay.host.widget.flatMap(gtk_widget_get_parent) == window.overlay
                }
                #expect(parent)

                overlay.perform { widget in
                    journal.performed.withLock { $0.append(GTKThread.isCurrent && Int(bitPattern: widget) == host) }
                }
                window.removeOverlays()
                window.addOverlay(overlay)
                #expect(address(of: overlay) == host)
                #expect(journal.fills.withLock { $0 } == [true])
                #expect(journal.performed.withLock { $0 } == [true])
            }
        }

        @Test func overlaysAreInTheOrderTheyWereAdded() async throws {
            try await withWindow { window, native in
                let first = emptyOverlay()
                let second = emptyOverlay()
                window.addOverlay(first)
                window.addOverlay(second)
                let hosts = try [#require(address(of: first)), #require(address(of: second))]
                #expect(children(of: native) == hosts)

                // An overlay added again goes to the top.
                window.addOverlay(first)
                #expect(children(of: native) == hosts.reversed())
                #expect(native.overlays.map { address(of: $0) } == hosts.reversed())
            }
        }

        @Test func framesAreMeasuredInPointsFromTheTopLeftCornerOfTheWebView() async throws {
            let bar = MenuBar { Menu("&File") { MenuItem("Open") {
            } } }
            try await withWindow(shown: true, bar: bar) { window, native in
                let overlay = emptyOverlay()
                // One set before the overlay has a host, and one set afterwards.
                overlay.setFrame(x: 10, y: 20, width: 30, height: 40)
                window.addOverlay(overlay)
                #expect(await wait { bounds(of: overlay, in: native) == [10, 20, 30, 40] })
                overlay.setFrame(x: 50.4, y: 60.6, width: 100, height: 80)
                #expect(await wait { bounds(of: overlay, in: native) == [50, 61, 100, 80] })

                // The menu bar is above the webview, and above the overlay.
                let inOverlay = try #require(bounds(of: overlay, in: native, fromWebView: false))
                #expect(inOverlay[1] > 61)
            }
        }

        @Test func anOverlayIsNeverSmallerThanItsWidgetsNeed() async throws {
            try await withWindow(shown: true) { window, native in
                let overlay = GTKOverlay { host in
                    let widget = gtk_label_new("")
                    gtk_widget_set_size_request(widget, 60, 50)
                    gtk_box_append(UnsafeMutablePointer(host), widget)
                }
                overlay.setFrame(x: 0, y: 0, width: 10, height: 10)
                window.addOverlay(overlay)
                #expect(await wait { bounds(of: overlay, in: native) == [0, 0, 60, 50] })
            }
        }

        @Test func aFrameThatGTKCannotHoldIsBroughtWithinItsLimits() async throws {
            try await withWindow(shown: true) { window, native in
                let overlay = emptyOverlay()
                let farthest = Double(GTKWindow.farthestEdge)
                overlay.setFrame(x: 0, y: 0, width: .infinity, height: 1e12)
                window.addOverlay(overlay)
                #expect(await wait { bounds(of: overlay, in: native) == [0, 0, farthest, farthest] })
                // The right edge isn't a number.
                overlay.setFrame(x: -.infinity, y: 0, width: .infinity, height: 40)
                #expect(await wait { bounds(of: overlay, in: native) == [-farthest, 0, farthest, 40] })
                overlay.setFrame(x: 10, y: 20, width: 30, height: 40)
                #expect(await wait { bounds(of: overlay, in: native) == [10, 20, 30, 40] })
            }
        }

        @Test func aHiddenOverlayOrOneWithoutAFrameIsNotVisible() async throws {
            try await withWindow { window, _ in
                /// Whether the overlay's host is visible, as GTK says.
                @MainActor func isVisible(_ overlay: GTKOverlay) -> Bool {
                    let host = overlay.host
                    return GTKThread.sync { host.widget.map { gtk_widget_get_visible($0) != 0 } ?? false }
                }
                let overlay = emptyOverlay()
                window.addOverlay(overlay)
                #expect(!isVisible(overlay))
                overlay.setFrame(x: 0, y: 0, width: 50, height: 50)
                #expect(isVisible(overlay))
                overlay.isHidden = true
                #expect(!isVisible(overlay))
                overlay.isHidden = false
                #expect(isVisible(overlay))
            }
        }

        // MARK: Removing

        @Test func removingOverlaysRemovesOnlyThoseChosenAndKeepsWhatIsInThem() async throws {
            try await withWindow { window, native in
                let first = overlayWithTextField()
                let second = emptyOverlay()
                window.addOverlay(first)
                window.addOverlay(second)
                let hosts = try [#require(address(of: first)), #require(address(of: second))]

                var asked: [Int?] = []
                window.removeOverlays { overlay in
                    asked.append(address(of: overlay))
                    return overlay === first
                }
                #expect(asked == hosts)
                #expect(children(of: native) == [hosts[1]])
                let keepsField = GTKThread.sync { [host = first.host] in
                    host.widget.flatMap(gtk_widget_get_first_child) != nil
                        && host.widget.flatMap(gtk_widget_get_parent) == nil
                }
                #expect(keepsField)

                // By default, every overlay is removed.
                window.removeOverlays()
                #expect(children(of: native).isEmpty)
                #expect(native.overlays.isEmpty)
            }
        }

        @Test func overlaysAreRemovedWhenTheWindowClosesAndCanBeAddedAgain() async throws {
            Session.prepare()
            let window = MenuWindow(page: LiteralPage(html: "<!doctype html>"), size: Size(width: 400, height: 300))
            Desktop.shared.attach(window)
            let overlay = overlayWithTextField()
            window.addOverlay(overlay)
            let host = try #require(address(of: overlay))
            window.close()
            #expect(window.native == nil)
            #expect(address(of: overlay) == host)

            Desktop.shared.attach(window)
            defer { window.close() }
            let native = try #require(window.native)
            #expect(children(of: native).isEmpty)
            window.addOverlay(overlay)
            #expect(children(of: native) == [host])
        }

        @Test func addingAnOverlayOfAnotherWindowMovesIt() async throws {
            try await withWindow { first, firstNative in
                try await withWindow { second, secondNative in
                    let overlay = emptyOverlay()
                    first.addOverlay(overlay)
                    let host = try #require(address(of: overlay))
                    second.addOverlay(overlay)
                    #expect(children(of: firstNative).isEmpty)
                    #expect(firstNative.overlays.isEmpty)
                    #expect(children(of: secondNative) == [host])

                    // The first window no longer has it, so it doesn't remove it.
                    first.removeOverlays()
                    #expect(children(of: secondNative) == [host])
                }
            }
        }

        @Test func releasingAnOverlayReleasesItsHostAndWhatItHolds() async throws {
            /// A GObject weak pointer to the host, which GLib sets to `nil` when the host is finalised, given by its
            /// address so that it can go to GTK's thread.
            let location = UnsafeMutablePointer<gpointer?>.allocate(capacity: 1)
            location.initialize(to: nil)
            defer { location.deallocate() }
            let address = Int(bitPattern: location)
            /// Whether the host still exists, asked on GTK's thread.
            func hostExists() -> Bool {
                GTKThread.sync {
                    UnsafeMutablePointer<gpointer?>(bitPattern: address)?.pointee != nil
                }
            }

            try await withWindow { window, _ in
                weak var held: Journal?
                do {
                    let journal = Journal()
                    held = journal
                    let overlay = GTKOverlay { _ in
                        journal.fills.withLock { $0.append(true) }
                    }
                    window.addOverlay(overlay)
                    let host = overlay.host
                    GTKThread.sync {
                        guard let widget = host.widget,
                              let location = UnsafeMutablePointer<gpointer?>(bitPattern: address) else {
                            return
                        }
                        location.pointee = UnsafeMutableRawPointer(widget)
                        g_object_add_weak_pointer(gObject(UnsafeMutableRawPointer(widget)), location)
                    }
                }
                // The window holds it.
                #expect(hostExists())
                window.removeOverlays()
                #expect(await wait(atMost: .seconds(5)) { held == nil && !hostExists() })
            }
        }

        @Test func addingAnOverlayToADetachedWindowIsAProgrammingError() {
            Session.prepare()
            let window = MenuWindow(page: LiteralPage(html: "<!doctype html>"))
            let overlay = emptyOverlay()
            let recorder = ProgrammingErrorRecorder()
            ProgrammingErrors.$recorder.withValue(recorder) {
                window.addOverlay(overlay)
                window.removeOverlays()
            }
            #expect(recorder.messages == ["MenuWindow.addOverlay(_:) was called on a window that is not attached"])
            #expect(address(of: overlay) == nil)
        }

        // MARK: Above the page

        @Test func anOverlayTakesTheClicksInItsRectangleAndThePageTheOthers() async throws {
            try await withWindow(shown: true) { window, native in
                let overlay = overlayWithTextField()
                overlay.setFrame(x: 100, y: 100, width: 100, height: 40)
                window.addOverlay(overlay)
                #expect(await wait { bounds(of: overlay, in: native) == [100, 100, 100, 40] })

                /// Whether the widget at a point of the webview is in the overlay, or in the webview.
                @MainActor func picked(at x: Double, _ y: Double) -> (inOverlay: Bool, inWebView: Bool) {
                    let window = native.window
                    let host = overlay.host
                    return GTKThread.sync {
                        let root: UnsafeMutablePointer<GtkWidget> = gObject(window.window)
                        var point = graphene_point_t(x: Float(x), y: Float(y))
                        var inRoot = graphene_point_t()
                        _ = gtk_widget_compute_point(window.content, root, &point, &inRoot)
                        let picked = gtk_widget_pick(root, Double(inRoot.x), Double(inRoot.y), GTK_PICK_DEFAULT)
                        /// Whether the picked widget is `widget` or one of its children.
                        func isIn(_ widget: UnsafeMutablePointer<GtkWidget>?) -> Bool {
                            guard let picked, let widget else {
                                return false
                            }
                            return picked == widget || gtk_widget_is_ancestor(picked, widget) != 0
                        }
                        return (isIn(host.widget), isIn(window.content))
                    }
                }
                #expect(picked(at: 150, 120) == (true, false))
                #expect(picked(at: 250, 120) == (false, true))

                overlay.isHidden = true
                #expect(picked(at: 150, 120) == (false, true))
            }
        }

        @Test func aModalDialogIsAboveTheOverlaysWhichItBlocks() async throws {
            try await withWindow { window, native in
                let before = emptyOverlay()
                window.addOverlay(before)
                let gtkWindow = native.window
                let layer = GTKThread.sync {
                    let layer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
                    _ = gtkWindow.showDialog(layer, focus: nil, defaultWidget: nil)
                    return Int(bitPattern: layer)
                }
                let after = emptyOverlay()
                window.addOverlay(after)
                let hosts = try [#require(address(of: before)), #require(address(of: after))]
                #expect(children(of: native) == hosts + [layer])

                /// Whether each overlay's host can take clicks and keys.
                @MainActor func acceptsInput() -> [Bool] {
                    let hosts = [before.host, after.host]
                    return GTKThread.sync {
                        hosts.map { host in
                            host.widget.map { gtk_widget_get_can_target($0) != 0 && gtk_widget_get_can_focus($0) != 0 }
                                ?? false
                        }
                    }
                }
                #expect(acceptsInput() == [false, false])
                GTKThread.sync {
                    gtkWindow.removeDialog(UnsafeMutablePointer(bitPattern: layer)!)
                }
                #expect(acceptsInput() == [true, true])
                #expect(children(of: native) == hosts)
            }
        }

        @Test func theKeyboardGoesBackToThePageWhenTheOverlayThatHadItGoes() async throws {
            try await withWindow(shown: true) { window, native in
                /// Whether the keyboard is on the overlay's field, and whether it's on the webview.
                @MainActor func focus(_ overlay: GTKOverlay) -> (onField: Bool, onWebView: Bool) {
                    let window = native.window
                    let host = overlay.host
                    return GTKThread.sync {
                        let focus = gtk_window_get_focus(window.window)
                        let field = host.widget.flatMap(gtk_widget_get_first_child)
                        let onWebView = focus.map {
                            $0 == window.content || gtk_widget_is_ancestor($0, window.content) != 0
                        }
                        // A GtkEntry gives the keyboard to its text, a child of its own.
                        let onField = focus.flatMap { focus in
                            field.map { focus == $0 || gtk_widget_is_ancestor(focus, $0) != 0 }
                        }
                        return (onField ?? false, onWebView ?? false)
                    }
                }
                /// Gives the overlay's field the keyboard.
                @MainActor func focusField(of overlay: GTKOverlay) {
                    let host = overlay.host
                    GTKThread.sync {
                        if let field = host.widget.flatMap(gtk_widget_get_first_child) {
                            _ = gtk_widget_grab_focus(field)
                        }
                    }
                }
                let overlay = overlayWithTextField()
                overlay.setFrame(x: 0, y: 0, width: 100, height: 40)
                window.addOverlay(overlay)
                #expect(await wait { bounds(of: overlay, in: native) != nil })

                focusField(of: overlay)
                #expect(focus(overlay) == (true, false))
                overlay.isHidden = true
                #expect(focus(overlay) == (false, true))

                overlay.isHidden = false
                focusField(of: overlay)
                #expect(focus(overlay) == (true, false))
                window.removeOverlays()
                #expect(focus(overlay) == (false, true))
            }
        }
    }
}
