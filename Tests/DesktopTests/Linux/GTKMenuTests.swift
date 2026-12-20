@testable import SwiftDuet
import CGTK
import Foundation
import Testing

/// A window with a menu bar of its own, whose items record what they did.
@Exposed
final class MenuWindow: Window {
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

    /// The window's menu bar.
    var bar: MenuBar? {
        didSet {
            updateMenuBar()
        }
    }

    /// The titles of the items chosen, in order.
    private(set) var chosen: [String] = []
    /// What the page reported, in order.
    private(set) var reports: [String] = []
    /// How many times the page loaded.
    private(set) var loads = 0

    override var menuBar: MenuBar? {
        bar
    }

    @Invocable func report(text: String) {
        reports.append(text)
    }

    /// Records that an item was chosen.
    func choose(_ title: String) {
        chosen.append(title)
    }

    /// Keeps the window hidden.
    override func didLoad() {
        loads += 1
    }
}

extension ScreenTests {
    /// Gives GTK menu bars, and chooses their items as GTK would.
    @MainActor
    @Suite(.serialized)
    struct GTKMenuTests {
        // MARK: Items

        @Test func titlesTakeGTKsMnemonics() {
            #expect(GTKMenuItem.title("&File") == "_File")
            #expect(GTKMenuItem.title("Save &As…") == "Save _As…")
            #expect(GTKMenuItem.title("Fish && Chips") == "Fish & Chips")
            #expect(GTKMenuItem.title("snake_case") == "snake__case")
            #expect(GTKMenuItem.title("Plain") == "Plain")
        }

        @Test func shortcutsTakeGTKsKeysAndModifiers() {
            let save = GTKMenuItem.Shortcut(KeyboardShortcut("s"))
            #expect(save.keyval == UInt32(GDK_KEY_s))
            #expect(save.modifiers == GDK_CONTROL_MASK.rawValue)
            let redo = GTKMenuItem.Shortcut(KeyboardShortcut("z", modifiers: [.command, .shift]))
            #expect(redo.modifiers == GDK_CONTROL_MASK.rawValue | GDK_SHIFT_MASK.rawValue)
            let help = GTKMenuItem.Shortcut(KeyboardShortcut(.function(1), modifiers: []))
            #expect(help.keyval == UInt32(GDK_KEY_F1) && help.modifiers == 0)
            let option = GTKMenuItem.Shortcut(KeyboardShortcut("k", modifiers: [.option, .control]))
            #expect(option.modifiers == GDK_CONTROL_MASK.rawValue | GDK_ALT_MASK.rawValue)
        }

        @Test func theStandardItemsHaveLinuxsTitlesAndShortcuts() {
            #expect(MenuItem.quit.title == "&Quit")
            #expect(MenuItem.quit.shortcut == "q")
            #expect(MenuItem.close.shortcut == "w")
            #expect(MenuItem.redo.shortcut == KeyboardShortcut("z", modifiers: [.command, .shift]))
            #expect(MenuBar.platformDefault == nil)
        }

        // MARK: Windows

        /// Attaches a window with a menu bar and a page, passes it to `body`, and closes it.
        private func withWindow(
            _ bar: MenuBar?,
            html: String = "<!doctype html>",
            configuration: WindowConfiguration = .normal,
            _ body: (MenuWindow, NativeWindow) async throws -> Void
        ) async throws {
            Session.prepare()
            let window = MenuWindow(
                page: LiteralPage(html: html),
                size: Size(width: 320, height: 200),
                configuration: configuration
            )
            window.contentSecurityPolicy = nil
            window.bar = bar
            Desktop.shared.attach(window)
            defer { window.close() }
            try await body(window, #require(window.native))
        }

        /// A menu bar whose items record their choice in `window`.
        private func bar(of window: @escaping @MainActor () -> MenuWindow?) -> MenuBar {
            MenuBar {
                Menu("&File") {
                    MenuItem("&Save", shortcut: "s") { window()?.choose("Save") }
                    MenuItem.separator
                    MenuItem("&Export", shortcut: "e") { window()?.choose("Export") }.enabled(false)
                    MenuItem.close
                }
                Menu.edit
            }
        }

        /// Whether GTK's window shows a menu bar.
        private func showsBar(_ native: NativeWindow) -> Bool {
            let window = native.window
            return GTKThread.sync { window.menuBar != nil }
        }

        /// Activates the action of the item titled `title`, as choosing it in GTK's menu would.
        private func activate(_ title: String, in native: NativeWindow) throws {
            let item = try #require(native.shownMenus.flatMap(\.allItems).first { $0.title == title })
            let window = native.window
            let name = "swiftduet.item\(item.id)"
            GTKThread.post {
                let widget: UnsafeMutablePointer<GtkWidget> = gObject(window.window)
                _ = gtk_widget_activate_action_variant(widget, name, nil)
            }
        }

        @Test(.enabled(if: Session.hasScreen, "GTK needs a display"))
        func aWindowShowsItsMenuBarAndItsItemsDoWhatTheySay() async throws {
            weak var reference: MenuWindow?
            try await withWindow(bar { reference }) { window, native in
                reference = window
                #expect(showsBar(native))
                #expect(native.shownMenus.map(\.title) == ["_File", "_Edit"])
                try activate("_Save", in: native)
                #expect(await wait { window.chosen == ["Save"] })
                // A disabled item does nothing.
                try activate("_Export", in: native)
                _ = await wait(atMost: .milliseconds(300)) { false }
                #expect(window.chosen == ["Save"])
            }
        }

        @Test(.enabled(if: Session.hasScreen, "GTK needs a display"))
        func changingTheMenuBarReplacesItAndTakingItAwayHidesIt() async throws {
            try await withWindow(MenuBar { Menu("&One") { MenuItem("A") {
            } } }) { window, native in
                #expect(native.shownMenus.map(\.title) == ["_One"])
                window.bar = MenuBar { Menu("&Two") { MenuItem("B") {
                } } }
                #expect(native.shownMenus.map(\.title) == ["_Two"])
                window.bar = nil
                #expect(native.shownMenus.isEmpty)
                #expect(!showsBar(native))
            }
        }

        @Test(.enabled(if: Session.hasScreen, "GTK needs a display"))
        func aWindowWithoutAFrameHasNoBarButItsItems() async throws {
            try await withWindow(MenuBar { Menu("&One") { MenuItem("A") {
            } } }, configuration: .normal.frameless(true)) {
                _, native in
                #expect(!native.shownMenus.isEmpty)
                #expect(!showsBar(native))
            }
        }

        @Test(.enabled(if: Session.hasScreen, "GTK needs a display"))
        func closeIsDisabledInAWindowThatCantBeClosed() async throws {
            try await withWindow(MenuBar { Menu("&File") { MenuItem.close } }, configuration: .normal.closable(false)) {
                window, native in
                let close = try #require(native.shownMenus.flatMap(\.allItems).first { $0.title == "_Close" })
                #expect(!close.isEnabled)
                try activate("_Close", in: native)
                _ = await wait(atMost: .milliseconds(300)) { false }
                #expect(window.isAttached)
            }
        }

        @Test(.enabled(if: Session.hasScreen, "GTK needs a display"))
        func theMenuBarKeepsTheContentAreasSize() async throws {
            let html = """
            <!doctype html>
            <script>
              const tell = () => be.invoke("report", { text: innerWidth + "x" + innerHeight });
              be.ready.then(() => { tell(); addEventListener("resize", tell); });
            </script>
            """
            try await withWindow(MenuBar { Menu("&One") { MenuItem("A") {
            } } }, html: html) { window, _ in
                #expect(await wait { window.loads == 1 })
                window.show()
                #expect(await wait { window.reports.last == "320x200" }, "\(window.reports)")
            }
        }

        @Test(.enabled(if: Session.hasScreen, "GTK needs a display"))
        func editingItemsReachThePage() async throws {
            let html = """
            <!doctype html>
            <input id="field" value="abc">
            <script>
              const field = document.getElementById("field");
              field.addEventListener("input", () => be.invoke("report", { text: JSON.stringify(field.value) }));
              be.ready.then(() => { field.focus(); be.invoke("report", { text: "ready" }); });
            </script>
            """
            try await withWindow(MenuBar { Menu.edit }, html: html) { window, native in
                #expect(await wait { window.reports == ["ready"] })
                try activate("Select _All", in: native)
                try activate("_Delete", in: native)
                #expect(await wait { window.reports.last == "\"\"" }, "\(window.reports)")
            }
        }

        @Test(.enabled(if: Session.hasScreen, "GTK needs a display"))
        func theApplicationsMenuBarIsShownByTheFirstWindowAttached() async throws {
            Session.prepare()
            let application = MenuBar { Menu("&Application") { MenuItem("A") {
            } } }
            let platform = Desktop.shared.platform
            let previous = platform.menuBar.bar
            platform.setMenuBar(ResolvedMenuBar(application, identities: MenuItemIdentities(), owner: "the tests"))
            defer { platform.setMenuBar(previous) }
            try await withWindow(nil) { _, first in
                #expect(first.shownMenus.map(\.title) == ["_Application"])
                try await withWindow(nil) { _, second in
                    #expect(second.shownMenus.isEmpty)
                }
            }
        }
    }
}

extension GTKMenuItem {
    /// The item and the items of its submenus, in order.
    var allItems: [GTKMenuItem] {
        switch kind {
        case let .submenu(children):
            [self] + children.flatMap(\.allItems)
        default:
            [self]
        }
    }
}
