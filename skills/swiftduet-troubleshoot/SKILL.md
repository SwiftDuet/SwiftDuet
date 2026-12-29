---
name: swiftduet-troubleshoot
description: Diagnose and fix SwiftDuet build, macro, generator, cassette, bridge, CSP, runtime programming-error, bundler/signing, and platform-specific (macOS/Windows/Linux) failures. Use whenever a SwiftDuet app fails to build, traps in debug, renders blank/opaque/404, drops messages, fails sd-cli generate/cassette/bundle, or behaves differently across macOS, Windows, and Linux.
---

# SwiftDuet Root-Cause Troubleshooting & Pitfalls

## 1. Triage Decision Tree
1. **Fails at `swift build` / macro / `sd-cli generate`?** → §2 (Build/Manifest/Cassette) or §3 (Macros/Generator).
2. **Worked in `HotRun` (`ExternalPage`), fails in `Run`/`Distribute` (`LocalPage`/`CassettePage`)?** → §4 (CSP / Origin / Cassette / Resource bundling).
3. **Traps in Debug (or logs `ProtocolError` / `AskError.protocolError` in Release)?** → §5 (Programming Error Matrix).
4. **Works on one OS, diverges on another?** → §6 (Platform Divergences).
5. **Fails in `sd-cli bundle`, signing, notarization, or packaged launch?** → §7 (Bundler & Compliance).

---

## 2. Build, Manifest, Trait & Cassette Failure Modes

| Symptom | Root Cause | Fix |
|---|---|---|
| `Cassette.embedded("Main")` is `nil` / all requests 404 in **release** build only | Linker `DeadStrip: true` or `LTO` stripped constructor in stale `*.cassette.c` lacking `__attribute__((constructor, used))`. | Regenerate C file with current `swift run sd-cli cassette pack ... --c-source` (verify `used` attribute). |
| `Cassette.embedded("Main")` is `nil` in **all** builds | C target (`FrontendCassette`) missing from executable's `dependencies`, or `--name` mismatched `CassettePage(embedded:)`. | Add `"FrontendCassette"` to app target `dependencies`; match `--name` (default: filename sans `.cassette`). |
| `sd-cli cassette` plugin skips cassette target on first run | SwiftPM ignores a C target containing no `.c` files yet. | Pass `--target <CTarget>` on first run, or run `swift run sd-cli cassette pack ... --c-source`. |
| Non-linked cassette fails to load from `Sources/FrontendCassette/` | SwiftPM never generates resource bundles for C targets. | Store resource-bundle `Main.cassette` in `Sources/<App>/Frontend/` with `resources: [.copy("Frontend")]`. |
| Generated `.js` from `SwiftDuetGenPlugin` returns 404 on import | Build-tool plugin always writes flat to bundle root by filename only; `.copy("Frontend")` keeps HTML in subfolder `Frontend/`. | Use `.process("Web")` (flattens HTML to bundle root) and load via `Bundle.module.url(forResource:withExtension:)`, OR switch to `sd-cli generate` CLI/command plugin. |
| Build error: plugin scanner disagreed with generator on `@Exposed` path | `SwiftDuetGenPlugin` uses a lightweight pre-build scanner (no `swift-syntax`). | Write `@Exposed("...")` as a single-line plain string literal without escapes. |
| `swift build --traits HotReloadable` breaks default traits | SwiftPM `--traits` replaces defaults unless `defaults` is named. | Use `--traits defaults,HotReloadable` (and `--scratch-path .build/HotRun` to isolate `.build`). |
| Same-package `.dynamic` library missing from `Frameworks/` | SwiftPM links in-package `.dynamic` targets statically into the executable. | Move the dynamic library into a separate local SwiftPM package. |
| `AppIdentity` unresolved / stale during `swift build` | `SDBundlerMailbox` target not depended on, or `Distribute.yaml` changed without refreshing mailbox. | Add `"SDBundlerMailbox"` dependency; run `swift run sd-cli bundle mailbox -p <profile>` and commit `AppIdentity.swift`. |
| `SwiftDuetTesting` compiles empty with warning | Linked in a release build (`SwiftDuetTesting` is `#if DEBUG` only). | Keep `SwiftDuetTesting` strictly in `.testTarget` dependencies. |

---

## 3. Macro & `sd-cli generate` Pitfalls

| Symptom | Root Cause | Fix |
|---|---|---|
| `can't find the type 'X'` / `superclass 'Y' isn't in the files read` | Generator is syntax-only (no compiled module inspection). | Include superclass/type directories in inputs; for external-module types, wrap in a local `Codable` DTO struct. |
| `can't infer the type of ...` on `@Tell` | Non-literal initializers (`.case`, `[]`, function calls, other properties) cannot be inferred syntactically. | Add explicit type annotation: `@Tell var mode: Mode = .idle`. |
| `dictionaries used from JavaScript need String or Int keys` | `JSONEncoder` encodes non-`String`/`Int` dict keys (even `Int64`, `UInt8`) as alternating arrays. | Use `String` or `Int` keys, or an array of structs. |
| `'T' has its own encode(to:) or init(from:)` | Generator cannot deduce custom JSON wire format. | Expose a separate synthesized-`Codable` DTO without custom `Codable` methods or `lazy` properties. |
| `'T' is private, so the TestPage members ... can't use it` | `--emit swift` / `SwiftDuetTestPagePlugin` uses `@testable import`, which sees `internal`+, not `private`/`fileprivate`. | Raise exposed type visibility to `internal`. |
| Duplicate JS name error only at runtime (not compile time) | Macros inspect one class at a time; subclass/superclass JS name collisions validate on first runtime use. | Rename via `@Tell("...")`, `@Invocable("...")`, or `@Ask("...")`. |
| JS `Decimal` rounding bugs | `Decimal` encodes as JSON number → IEEE-754 float64 precision loss in JS. | Transmit exact values (money) as `Int` (cents) or `String`. |
| Debug trap `… is too large for JavaScript, whose numbers hold every integer only up to ±9007199254740991`; or, in release, a 64-bit ID that comes back as another one | A JS `number` is float64, so integers beyond ±(2^53 − 1) round silently. Only debug builds look for them, in both directions. | Declare large numbers as `String` in DTOs and in `@Tell`/`@Invocable`/`@Ask`; convert in Swift with `String(id)` and `Int64(text)`. |

---

## 4. Bridge, CSP, Serving & Lifecycle Pitfalls

| Symptom | Root Cause | Fix |
|---|---|---|
| Scripts/handlers work in `HotRun` (`ExternalPage`), blocked in `Run`/`Distribute` | `ExternalPage` gets **no** CSP header; `LocalPage`/`CassettePage` enforce `script-src 'self'; object-src 'none'; base-uri 'self'` (blocks inline `<script>`, `onclick=`, `eval`, external CDNs). | Move inline scripts/handlers to external ES modules, or customize `Window.contentSecurityPolicy`. Always test with `LocalPage`/`CassettePage`. |
| Hardcoded `be://be.localhost/...` breaks on Windows | Windows serves from `https://be.localhost` (macOS/Linux: `be://be.localhost`). | Use relative URLs in HTML/CSS/JS. |
| Hidden window unexpectedly appears after reload | Default `Window.didLoad()` calls `show()` on *every* load. | Override `didLoad()` when controlling visibility manually (status-item windows suppress auto-show). |
| `updatePage()` does not pick up new `overrides:` closure | `updatePage()` compares pages via `AnyHashable`; closures are excluded from equality. | Encode changing state in `queryItems:` or dispatch inside a stable closure reading Swift state. |
| Window goes permanently blank after repeated web crashes | SwiftDuet auto-reloads crashed web process up to 3×/min, then stops and logs error. On Windows, WebView2 browser-process crash never auto-recovers. | Inspect `SDLogger` for crash loop; reduce page memory or isolate heavy windows from shared `WebProcessGroup`. |
| `be.answer` throws `TypeError` | Registering a second handler for the same question name without calling the prior unsubscribe function. | Call stored `unanswer()` before re-registering (e.g., in React `useEffect` cleanup). |
| `@Ask` hangs or throws `.cancelled` / `.noAnswer` | `.noAnswer`: JS never registered `answer()` (or registered after question arrived). `.cancelled`: page navigated, window closed, or `Task` cancelled. Default timeout = 10s. | Register `answer()` at module init; handle `AskError`. In `TestPage`, reserve `page.question.<name>()` *before* starting the `Task`. |
| Second `present(_:)` dialog immediately returns `nil`/cancelled | Each window allows only 1 active dialog (file/print/share/modal) at a time; concurrent calls are ignored with a warning. `ModalDialog`/`PrintDialog`/`ShareSheet` require a visible window. | Guard re-entrancy in Swift state; await prior `present(_:)` completion. |
| Dragging files triggers nothing / drops ignored | `.acceptsFileDrops(true)` missing, or element lacks `data-be-drop="zone"`. Internal-origin drags intentionally stay in-page. | Enable `.acceptsFileDrops(true)`; add `data-be-drop="name"`; style hover with `[data-be-drop-active]`. |

---

## 5. Programming Errors (Debug Fatal Trap → Release Log + Fallback)
Inside `TestPage`, these record a `Testing.Issue` instead of trapping. Check immediately when Debug traps:

| Subsystem | Trigger | Release Fallback |
|---|---|---|
| Bridge / JSON | Malformed JSON, unknown key/method, wrong type, missing/extra arg, `Double.nan`/±∞, integer beyond ±(2^53 − 1) (debug only), 2-key associated-value enum object, `@Ask` on detached window or `WebSitePage` | `ProtocolError` / `AskError.protocolError` / dropped (large integers: passed on, maybe rounded) |
| `Window` / `Page` | Missing `override var page`; `updatePage()` inside `page` getter; `startPath` without leading `/` or with `?`; `WebSitePage` non-`http(s)` or hostless URL; invalid `PageResponse` status (outside 200–299/400–599) or Range mismatch (`200` for ranged request, `206`/`416` for unranged); `addOverlay` on detached window; `shape(for:)` on framed/status-item window; invalid `Color` string literal | Error page / `500` / ignored / black |
| `MenuBar` | Uppercase shortcut letter; unmodified non-function key shortcut (or Shift-only); function key outside F1–F12; duplicate shortcut in same bar; `updateMenuBar()` inside `menuBar` getter | Lowercased / shortcut omitted / no-op |
| `Hotkey` | Same shortcut rules as `MenuBar`; duplicate or empty `id`; shortcut of another hotkey in the list or of an item of the window's menu bar; `updateHotkeys()` inside `hotkeys` getter | Lowercased / hotkey omitted / no-op |
| `ModalDialog` / `FileDialog` | 0 actions or >1 `.cancel()` action; `FileType` extension containing `.` or `*` | No cancel action / invalid |
| `UserSettings` | Accessed before configuring `Desktop.shared.userSettings`; empty key or case-only collision (`"Zoom"` vs `"zoom"`); non-finite `Double` | In-memory / rejected |
| `Secrets` | Missing/invalid `Desktop.shared.applicationID`; key outside `[a-z0-9._-]+` (no uppercase!) | Throws `SecretsError.invalidName` (>2560 B throws `.tooLarge`) |
| `Clipboard` | Used before `Desktop.shared.run()`; non-PNG bytes in `setPNGImage`; empty or non-file URLs in `setFileURLs` | `nil` / no-op |
| `StatusItem` | Assigning a `Window` already attached by app; `StatusItemIcon` with no image for current platform | Empty / ignored |

---

## 6. Cross-Platform Divergences (macOS / Windows / Linux)

| Area | macOS | Windows | Linux |
|---|---|---|---|
| **Transparency / HUD / `WebProcessGroup`** | Requires `ApplePrivateAPIs` trait (`drawsBackground` / `_relatedWebView`). Without it: opaque / separate process + debug warning. `visualEffect` with `webViewDrawsBackground == true` = programming error. | Transparency works via DWM. `systemBackdrop` with `webViewDrawsBackground == true` = programming error; before Windows 11 22H2: no material, page keeps its background + debug warning; plain colour if the user turned transparency effects off; ignored in a `StatusItem`'s window. `WebProcessGroup` unsupported (always own process + debug warning). | Transparency native (`isOpaque: false` needs `webViewDrawsBackground: false`). `WebProcessGroup` uses `related-view`. |
| **`webViewOpacity`** | Smooth `0...1` (`alphaValue`). | **Binary:** `< 0.5` hidden, `>= 0.5` opaque (WebView2 HWND limitation). | Smooth `0...1`. |
| **Position / Max Size / Shape / Attention** | Full support (`shape(for:)` macOS-only). `inspectable` needs macOS 13.3+. | Full position/max/attention; `shape(for:)` not implemented (never called). | `position` always `nil` (sets ignored); `maximumSize` not enforced on user resize; `shape(for:)` & `requestAttention` no-ops. |
| **Focus & Clipboard** | Full support. `appKit.acceptsFirstMouse` defaults `false` (`true` on `.tool`). | Full support; first click always reaches page. | Wayland: `activate()` won't steal focus without activation token; clipboard unreadable without keyboard focus; copied data clears on exit without clipboard manager. |
| **Media & Memory** | `be://` Range streaming works. | `https://be.localhost` Range streaming works. | WebKitGTK cannot play audio/video from `be://` custom scheme. High RSS from THP → call `Desktop.Linux.disableTransparentHugePages()` *before* first `Desktop.shared` access. |
| **Menus** | Single top menu bar (main window's, else delegate's). Panel's `menuBar` never shown. | Per-window menu bar; delegate's attaches only to first window if it lacks one. Frameless hides bar, keeps shortcuts. White menus in dark mode: SwiftDuet's `WindowsUndocumentedAPIs` trait is off (add `.defaults` to its `traits:`). | Same as Windows. |
| **File Drops** | Intercepted before WebKit (no HTML5 drop events). | Goes through HTML5 drag/drop + `postMessageWithAdditionalObjects`. | Capture-phase `GtkDropTargetAsync` intercepts before WebKitGTK. |

---

## 7. Bundler (`sd-cli bundle`) & Compliance Traps

| Symptom | Root Cause | Fix |
|---|---|---|
| Invalid YAML on profile inheritance or `#GitTag` | Unquoted `Mac: Base:` contains `: `; unquoted `#GitTag` parsed as YAML comment. | Quote keys/values: `"Mac: Base":`, `Version: "#GitTag-#GitCommit"`. |
| Env macro left unexpanded literally | Used `$VAR`, `${VAR}`, or `$(VAR)`. | Use `($VAR)` syntax (errors if unset). |
| `Distribution: AppStore` rejected by bundler | `ApplePrivateAPIs` trait active, `Sandbox: false`, `Notarization`/`DiskImage` present, or missing `Category`/`ProvisioningProfile`/`Apple Distribution` cert. | Disable `ApplePrivateAPIs`; use `InstallerPackage` + `AppStore` certs + `Sandbox: true` (default). |
| Linux app traps at launch: `unable to find bundle named …` | Its folder is named exactly `Linux`: Foundation resolves `Bundle.main` two directories above. `sd-cli bundle` warns of it (`-o`, `TapeArchive.RootDirectory`); `Packaging: wrappe` is unaffected. | Rename the folder, e.g. `MyApp-Linux`. |
| In a Flatpak, external pages/requests fail, no status item, or no sound | The sandbox lacks the permission. | `LinuxElfFolder.Flatpak.Permissions: [Network, StatusItems, Audio]`; anything else in `FinishArguments`. |
| `… AppID is …, which can't identify a Flatpak` | Flatpak needs ≥ 3 parts, `-` only in the last. | Change `AppID` and `Desktop.shared.applicationID` together (settings and secrets are kept by identifier). |
| `DiskImage` fails via `swift package ... sd-cli bundle` | `diskutil image create from` (and sparsebundle mount for `.DS_Store`) fails inside SwiftPM plugin sandbox. | Run `swift run sd-cli bundle -p <profile> -o Distributables` directly outside plugin sandbox. |
| `LTO: thin\|full` fails to build | Known Swift 6.4 `swiftbuild` engine issue with `--experimental-lto-mode`. | For single-arch builds, add `SwiftBuildFlags: ["--build-system", "native"]`, or set `LTO: none`. |
| Windows `Packaging: static` warns & falls back to `wrappe` | `Configuration: debug` cannot static-link Swift stdlib on Windows (`SwiftOnoneSupport` clash). | Use `Configuration: release` or `Packaging: copy`/`wrappe`. |
| Windows `ZipArchive` fails or writes broken paths | Requires PowerShell 7 (`pwsh`), not Windows PowerShell 5.1 (writes `\` separators). | Install `pwsh` (`winget install Microsoft.PowerShell`). |
| Windows version error (>65535) | Win32 `FILEVERSION`/`PRODUCTVERSION` uses four 16-bit uints. | Keep `X`, `Y`, `Z`, `BuildNumber` ≤ 65535. |
| `Capabilities` rejected without `Signature` | macOS entitlements live in the code signature. | Add `Signature: { Identity: "-" }` (ad-hoc) for local builds, or real cert for distribution. |
| Missing usage description crash on macOS camera/mic/etc. | Entitlement set in raw `.entitlements` without matching `NS*UsageDescription` in `Info.plist` (caught by `--apple-compliance-check` for `DeveloperID`/`AppStore`). | Declare via `Capabilities` (auto-writes both entitlement and `Info.plist` key). |
