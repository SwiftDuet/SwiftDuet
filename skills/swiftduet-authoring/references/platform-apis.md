# SwiftDuet Platform-Specific & Specialized APIs Reference

Tier-2 reference for `swiftduet-authoring`. Load when implementing native overlays, non-rectangular window shapes, status items (menu bar / system tray), printing, Linux THP tuning, or per-OS `WindowConfiguration` overrides.

## 1. Native Overlays Above the Page (`#if os(...)`)
All three platforms expose `Window.addOverlay(_:)` and `Window.removeOverlays(where:)` (default `{ _ in true }`).
- **Lifecycle invariant:** Window MUST be attached when calling `addOverlay` (otherwise programming error). Closing removes overlays while keeping views/hosts alive → re-add them in `didAttach()`.
- **Layout contract:** Frontend reserves an empty DOM slot, measures `getBoundingClientRect()`, and passes `(x, y, width, height)` in points (top-left origin of content area) to an `@Invocable` method that positions the overlay. Overlays sit above everything the page draws and are not clipped/scrolled by DOM.

| Platform | Type & API | Threading & Notes |
|---|---|---|
| macOS (`#if os(macOS)`) | `NSView` (e.g., `NSHostingView`, `AVPlayerView`) | Flipped container (`isFlipped == true`); `view.frame` uses top-left points directly. |
| Windows (`#if os(Windows)`) | `Win32Overlay(fill: @Sendable (HWND) -> Void, handleMessage: (@Sendable (HWND, UINT, WPARAM, LPARAM) -> LRESULT?)? = nil)` | `fill` & `handleMessage` run on **windows' thread** (never block on main actor). `setFrame(x:y:width:height:)` in points; `isHidden`; `handle: HWND?`. Child HWND is opaque. |
| Linux (`#if os(Linux)`) | `GTKOverlay(fill: @Sendable (OpaquePointer) -> Void)` | `fill` & `perform(_:)` run on **GTK thread**. Host is a vertical `GtkBox` (`OpaquePointer`). SwiftDuet's `CGTK` is internal—define your own `.systemLibrary` over `gtk4` headers to cast and populate it. `setFrame(x:y:width:height:)` from webview corner; `isHidden`. |

## 2. Shaped Windows (`WindowShape` & `ShapePath`)
- Override `open func shape(for size: Size) -> WindowShape` (default `.rectangle`). Call `invalidateShape()` when state changes shape.
- **Constraints:** Only valid on **frameless**, non-status-item windows (otherwise programming error → stays rectangular). Currently macOS-only (not called on Windows/Linux). Reverts to `.rectangle` in full screen.
- **Cases:**
  - `.rectangle`
  - `.roundedRectangle(cornerRadius: Double, style: CornerStyle = .continuous)` (`.circular` | `.continuous`)
  - `.path(ShapePath)` — nonzero winding rule; top-left origin, y downwards (`move(to:)`, `addLine(to:)`, `addQuadCurve`, `addCurve`, `closeSubpath()`, `addRect`, `addEllipse`).
  - `.image(png: Data, scale: Double = 1, insets: EdgeInsets = .zero)` — 9-slice opaque mask.
- **Hit testing (macOS):** Clicks outside mask pass through to underlying windows (`mouseDidLeave()` fires); resizable windows retain a 4pt edge / 8pt corner resize margin.

## 3. Status Items (Menu Bar / System Tray)
Subclass `@MainActor open class StatusItem`, attach with `Desktop.shared.attach(_:)`, remove with `Desktop.shared.detach(_:)`, refresh via `update()`.
- **Overrides:**
  - `icon: StatusItemIcon` (must supply an image for current OS or programming error once + hidden)
  - `toolTip: String?` (hover tooltip + accessibility label)
  - `menu: Menu?` (build with titleless `Menu { ... }`)
  - `opensMenuOnClick: Bool` (`true` default; set `false` if item has a menu, no window, and overrides `didClick()`)
  - `window: Window?` (attached hidden by item; MUST NOT already be attached by app; `didLoad()` does not auto-show; excluded from `terminatesAfterLastWindowClosed`)
  - `keepsWindowLoaded: Bool` (`true` default; `false` attaches on click & closes when hidden to free web process memory)
  - `showsWindowBeforeLoading: Bool` (`false` default)
  - `didClick()` (primary click handler when `window != nil` or `opensMenuOnClick == false`; toggles `window` by default)
- **Availability & tray-only apps:** Check `StatusItem.isAvailable` (always `true` on macOS/Windows; checks D-Bus `StatusNotifierWatcher` on Linux, blocking ≤1s; in a Flatpak, always `false` without the profile's `Permissions: [StatusItems]`). For tray-only apps without normal windows, set `Desktop.shared.terminatesAfterLastWindowClosed = false` and `Desktop.shared.showsDockIcon = false` (macOS), and start with `Desktop.shared.run(prewarmsWebView: false)`.
- **`StatusItemIcon`:** `.png(_:light:dark:)` (`Data` or `URL`, all platforms; template on macOS when no light/dark variants), `.appleSFSymbol(_:)` (macOS), plus `.appKit { ... }` (`image`, `lightImage`, `darkImage`, `scale: 2`, `isTemplate: true`), `.win32 { ... }` (`image`/`lightImage`/`darkImage` as `.ico(URL)` or `.png(Data)`), `.gtk { ... }` (`themeName`, `png`). Last modifier wins per platform.

## 4. Printing (`PrintDialog`)
`let outcome: PrintOutcome = await window.present(PrintDialog.print(doc).orientation(.landscape).showsDialog(true).printsBackgrounds(true))`
- **Requires visible window** (restores if minimized). Shares the 1-active-dialog-per-window slot.
- `PrintDocument`: `.page(any Page)` (rendered in hidden webview with window's CSP, **no `be.js`/bridge**, printed after `load` event using CSS `@page`/`@media print`), `.pdf(Data)`, `.pdfFile(URL)`.
- `PrintOutcome`: `.printed` | `.cancelled` | `.failed`.
- Per-OS config closures:
  - `.appKit`: `jobTitle`, `orientation`, `showsPrintPanel` (`true`), `showsProgressPanel` (`true`), `printsBackgrounds` (`true`), `pdfScaling` (`.none`|`.toFit`|`.downToFit`), `rotatesPDFPages` (`true`).
  - `.win32`: `orientation`, `showsDialog` (`true`), `printsBackgrounds` (`true`), `printsHeaderAndFooter` (`false`), `scaleFactor` (`1`, `0.1...2`).
  - `.gtk`: `orientation`, `showsDialog` (`true`), `printsBackgrounds` (`true`), `title`.

## 5. Sharing (`ShareSheet`)
`let outcome: ShareOutcome = await window.present(.share(.file(url), .text("…")).title("Report").anchor(rect))`
- **Availability:** `ShareSheet.isAvailable` is `true` on macOS, `true` on Windows 10 version 2004+, and always `false` on Linux (no system share sheet). Publish it with `@Tell` and hide the button when `false`; presenting anyway logs a warning and returns `.unavailable`.
- **Requires visible window** (restores if minimized). Shares the 1-active-dialog-per-window slot. Not modal.
- `ShareItem`: `.text(String)`, `.link(URL)` (`http`/`https` only), `.file(URL)` (existing file, not a directory). An empty list, another link scheme, or a non-file URL in `.file` is a programming error. `.share(_:)` takes variadic items or an array.
- `ShareOutcome`: `.shared` (user chose a destination; NOT proof of delivery) | `.cancelled` | `.failed` | `.unavailable`.
- `.title(_:)`: handed over with the content on Windows, whose share window may not show it (default: first file's name, then window title); subject of the chosen service on macOS.
- `.anchor(_:)`: macOS only; page area from `getBoundingClientRect()` that the popover opens from (default: pointer, then page center).
- Windows takes one text and one link: texts are joined by newlines, and several links are added to the text.

## 6. Linux Process Memory Tuning
```swift
#if os(Linux)
Desktop.Linux.disableTransparentHugePages() // MUST be called BEFORE first Desktop.shared access
#endif
```
Sets `PR_SET_THP_DISABLE` before GTK initializes; inherited by WebKitGTK child processes to avoid 2 MiB THP page bloat.

## 6. Per-Platform `WindowConfiguration` Sub-Structs

| Struct | Fields & Defaults |
|---|---|
| `AppKitWindowConfiguration` | `kind` (`.window`\|`.panel`), `styleMask` (`[.titled, .closable, .miniaturizable, .resizable]`; `.utilityWindow`/`.hudWindow` panel-only), `level` (`.normal`\|`.floating`), `hidesOnDeactivate` (`false`), `acceptsFirstMouse` (`false`; `true` on `.tool`), `isOpaque` (`true`), `backgroundColor` (`.standard`\|`.clear`\|`.color(Color)`), `hasShadow` (`true`), `webViewDrawsBackground` (`true`; `false` needs `ApplePrivateAPIs`), `webViewIsInspectable` (`DEBUG`, macOS 13.3+), `webViewAcceptsFileDrops` (`false`), `visualEffect: VisualEffect?` (`material`, `blendingMode`, `state`; requires `webViewDrawsBackground == false`), `contentMinSize`, `contentMaxSize`, `weak owner: Window?` |
| `Win32WindowConfiguration` | `style` (`[.caption, .minimizeBox, .maximizeBox, .thickFrame]`), `extendedStyle` (`.toolWindow`, `.topmost`), `isOpaque` (`true`), `webViewDrawsBackground` (`true`), `webViewIsInspectable` (`DEBUG`), `webViewAcceptsFileDrops` (`false`), `backgroundColor: Color?`, `systemBackdrop: SystemBackdrop?` (`.mica`\|`.micaAlt`\|`.acrylic`; requires `webViewDrawsBackground == false`—`.systemBackdrop(_:)` sets both; Windows 11 22H2+), `isCloseEnabled` (`true`), `minimumClientSize`, `maximumClientSize`, `weak owner: Window?`, `isOwnedByActiveWindow` (`false`; `true` on `.tool`), `icon: URL?` (`.ico`), `pngIcon: Data?` (wins over `icon`) |
| `GTK4WindowConfiguration` | `isResizable` (`true`), `isDeletable` (`true`), `isDecorated` (`true`), `isOpaque` (`true`; `false` also needs `webViewDrawsBackground == false`), `webViewDrawsBackground` (`true`), `webViewIsInspectable` (`DEBUG`), `webViewAcceptsFileDrops` (`false`), `backgroundColor: Color?`, `minimumContentSize`, `maximumContentSize` (code/fit only; GTK 4 cannot cap user resize), `weak transientFor: Window?`, `isTransientForActiveWindow` (`false`; `true` on `.tool`) |
