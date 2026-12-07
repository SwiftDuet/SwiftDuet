# SwiftDuet — What the Windows port still needs

The Windows port, with Win32 and WebView2, has what the design asks of a port: windows and their pages, the bridge, the serving of pages, the navigation policy, the window's settings, drag regions, file dialogs, printing, menu bars, the windows' icons, status items, the user's settings in the registry and the clipboard. It builds on Windows and passes its tests there. This list holds what remains: what wasn't verified and what is open. The design is in [ArchitectureDesign.md](ArchitectureDesign.md), section 4.7, and the decisions and open questions in [Decisions.md](Decisions.md).

## To verify

- [ ] **The tests with symbolic links**, which Windows makes only for an administrator or in Developer Mode, so that the tests that need them are skipped without it: `CassetteTests` and `ServingTests` leave out their fixture's links, and `sdgen`'s `PathTests` and `WatcherTests` the links' tests and part. Run the tests once with Developer Mode on; in particular, that `LocalPage` serves a link inside its directory and refuses one that leads outside, resolved by `GetFinalPathNameByHandleW`.
- [ ] **The clipboard with other applications**, by hand:
  - [ ] An image copied from Paint, from a browser and from Snipping Tool reads as PNG, with its alpha channel where it has one, and one that SwiftDuet wrote pastes in Paint, Word and a browser.
  - [ ] Files copied in Explorer read back, and those that SwiftDuet wrote paste there as a copy.
- [ ] **The sample apps**: Clicker and DuetPaint after the rename, and CassetteApp, and the Python scripts of all of them, which were written on macOS.

## Open

- [ ] **Mica and Acrylic**, the system's materials, as window settings.
- [ ] **The invisible borders** that Windows draws around a window, which count as its frame: whether `position` should leave them out.
- [ ] **WebView2's browser keys and developer tools**: which of its keys (reloading, printing, finding…) and whether its developer tools an application should have.
- [ ] **The message about a missing WebView2 Runtime**, which is in English: its language, and whether an application should be able to show its own.
- [ ] **The name of a print job**, which is the page's title: whether it can be another.
