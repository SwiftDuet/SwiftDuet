# SwiftDuet — What the Apple port still needs

The macOS port, with AppKit and WebKit, was the first, and has what the design asks of a port: windows and their pages, the bridge, the serving of pages, the navigation policy, the window's settings, drag regions, file dialogs, printing, menu bars, web process groups, and the user's settings in the user defaults. This list holds what remains open. The design is in [ArchitectureDesign.md](ArchitectureDesign.md), section 4.7, and the decisions and open questions in [Decisions.md](Decisions.md).

## To verify

- [ ] **The status items' icons after `StatusItemIcon` took `WindowConfiguration`'s pattern**, written on Windows without compiling them: `NativeStatusItem`'s images from `AppKitStatusItemIcon`, and `AppKitStatusItemTests`. In particular:
  - [ ] An icon with an image for a light and a dark menu bar, which an `NSImage` drawing handler draws for `NSAppearance.currentDrawing()`: that it builds under Swift 6's concurrency checking, and that it changes with the menu bar's appearance without being made again.
  - [ ] UUIDBar, whose icon is now `.png(…, light: …).appleSFSymbol("number.square")`, still shows the symbol.
- [ ] **`sdgen --watch` after it took inotify on Linux**, changed on Linux without compiling it on macOS: `SourceWatcher`'s conditions, which FSEvents now shares with inotify, and that `WatcherTests` pass with FSEvents, among them the removal of a symbolic link.
- [ ] **The clipboard in an application of the App Store's sandbox**: that the files that `fileURLs()` reads, copied in the Finder, can be opened, as files dropped on the application can. And, on the macOS that asks the user before an application reads the pasteboard, what reading without the user pasting does: whether `NSPasteboard`'s `accessBehavior` and its `detect…` methods should be used.

## Open

- [ ] **`_relatedWebView`**, the only way WebKit shares a process between webviews on macOS, which it deprecated in macOS 15.2 and ignores while site isolation is on: what takes its place before WebKit turns site isolation on, or removes it. On macOS 27.2 it still shares the process, which `WebViewTests.windowsOfAGroupShareAWebProcessOnlyWithPrivateAPIs` checks.
- [ ] **The Dock's menu.**
