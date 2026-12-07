# SwiftDuet — What the Linux port still needs

The Linux port, with GTK 4 and WebKitGTK, has what the design asks of a port: windows and their pages, the bridge, the serving of pages, the navigation policy, the window's settings, drag regions, file dialogs, printing, menu bars, the windows' icons, termination by `SIGTERM`, the files of the command line and the user's settings. This list holds what remains: what wasn't verified, what is open, and what GTK 4 or WebKitGTK don't allow. The design is in [ArchitectureDesign.md](ArchitectureDesign.md), section 4.7, and the decisions and open questions in [Decisions.md](Decisions.md).

## To verify

- [ ] **By hand, on Linux**, what the tests can't do without a mouse and a keyboard:
  - [ ] Dragging a window by its `data-be-drag` regions, and double-clicking them, as the user's `gtk-titlebar-double-click` says.
  - [ ] The shortcuts of the menu bars with real keys: those of the application's items before the page, and the editing ones in the page.
  - [ ] File and print dialogs that the user answers, through the desktop's portal.
  - [ ] `<input type="file">`, whose dialog WebKitGTK shows itself.
  - [ ] Transparent windows, which the tests only check on GTK's side.
- [ ] **The clipboard**, written on macOS without compiling it: `NativeClipboard` in `Platforms/GTK`, which has no tests on Linux yet. In particular:
  - [ ] That it compiles against GTK's headers: the types that Swift gives `GdkClipboard`, `GdkContentFormats`, `GdkFileList` and `GdkTexture`, and `g_object_unref` as `g_slist_free_full`'s `GDestroyNotify`.
  - [ ] Text, an image and files read back as written, and the files' text hidden, with tests in `SwiftDuetLinuxTests`.
  - [ ] Files copied in GNOME's Files and KDE's Dolphin read back, and those that SwiftDuet wrote, as a `GdkFileList`, paste in both; whether they need `x-special/gnome-copied-files` too.
  - [ ] `clear()`, `gdk_clipboard_set_content` with no content, empties the clipboard of other applications too, and not only the application's own.
  - [ ] On Wayland, reading without the keyboard's focus returns `nil` rather than an old content.
- [ ] **`sdbundler`'s `LinuxElfFolder` on a desktop**: UUIDBar's folder, with its icons and `Packaging: copy`, `static` or `wrappe`, runs from another folder with the toolchain and the build hidden, the packed one from what it unpacks into `~/.local/share`; installed with `install.sh`, on XFCE with X11, its `.desktop` file is valid, launches it by its ID, and gives its window its icon through `StartupWMClass`. What remains is UUIDBar launched from the desktop's menu, with its name and icon, and its windows matched with the `.desktop` file, on GNOME and KDE, with Wayland.
- [ ] **CassetteApp on Linux**: `Scripts/HotRun.py`, and its `HotReloadable` trait, with Vite's development server as an `ExternalPage`.

## Open

- [ ] **Audio and video of the pages that SwiftDuet serves.** WebKitGTK plays media only from `blob`, `data`, `file`, `http` and `https` URLs, not from `be://`. `WEBKIT_GST_ALLOWED_URI_PROTOCOLS` adds others in WebKit's code, but it isn't documented and doesn't reach the webview's process. A local HTTP server for media only would work, with a piece and security questions of its own.
- [ ] **Edges to resize a window without a frame by.**
- [ ] **The page of a hidden window**, which has no size until the window is first shown, because GTK doesn't lay out hidden windows.
- [ ] **Printing a PDF document without the dialog to a default printer that doesn't accept PDF**, which would need the document drawn with cairo.
- [ ] **The application's ID at run time**: GTK's application is created without one (`GTKThread.swift`), so desktops match the windows with the `.desktop` file that `sdbundler` writes only by `StartupWMClass`, the executable's name, and GTK can't hear the session's request to end, `query-end`, through D-Bus. The application knows it from `AppIdentity` in `SDBundlerMailbox`; how it gives it to SwiftDuet, which doesn't depend on the application, is open ([Decisions.md](Decisions.md)).

## Not possible with GTK 4

These are documented where the API offers them, and change nothing on Linux:

- A window's position, which GTK 4 neither tells nor lets applications choose, on Wayland or on X11; `position` is `nil`, and `didMove(to:)` is never called.
- A maximum size that bounds the user; `maximumSize(_:)` bounds only `size` and a window fitted to its page.
- `minimizable(false)` and `floating(true)`: GTK 4 has no window without its button to minimise, and no level that floats.
- `requestAttention(_:)`: GTK 4 has no way to ask.
- Activating a window that is already on the screen, on Wayland, whose desktops give the focus only with a token from the user's own action.
