---
name: swiftduet-authoring
description: "Author SwiftDuet applications and headless tests: Desktop, DesktopDelegate, Window subclasses, WindowConfiguration, Page types (LocalPage, CassettePage, LiteralPage, ExternalPage, WebSitePage, overrides), bridge macros (@Exposed, @Tell, @Invocable, @Ask), Swift-to-TS/JS Codable type mapping, generated bindings and be runtime, CSP/data-be-drag/data-be-drop, menus, dialogs, UserSettings, Secrets, Clipboard, LoopbackRedirect, and SwiftDuetTesting TestPage. Use when writing or modifying SwiftDuet Swift/TS/JS app code or window unit tests."
---

# SwiftDuet Application Authoring & Testing

## 1. Core Architectural Invariants
1. **Single source of truth in Swift:** Frontend renders state and requests mutations; NEVER mutates Swift state directly. Any load/reload/re-attach starts with JS `hello` → Swift pushes complete `@Tell` state.
2. **`@MainActor` isolation:** `Desktop`, `Window`, `StatusItem`, `UserSettings`, `Secrets`, `Clipboard`, `TestPage` are `@MainActor`. Never block the main actor (no nested modal run loops).
3. **Three-primitive bridge, single ordered channel:** All Swift→JS messages (`tell`, invoke reply, `ask`) serialize in order on one channel. When an `@Invocable` reply arrives, every `@Tell` mutation made during that call has ALREADY arrived.
4. **Synchronous `@Invocable`, immediate `@Tell`:** `@Invocable` methods MUST be synchronous (validate/mutate synchronously; spawn `Task` for async work and publish progress via `@Tell`). `@Tell` is never batched—pack cohesive UI state into one `Codable & Equatable` view-model struct to emit atomically.
5. **Fail-fast contract:** Developer/protocol mistakes trigger `programmingError()` → `fatalError` in `DEBUG` (recorded as `Testing.Issue` inside `TestPage`), logged + documented fallback in `RELEASE`. Expected domain failures throw Swift `Error` from `@Invocable` → reject JS `Promise` with `be.BeError(type, message)`.

## 2. Application Lifecycle (`Desktop` & `DesktopDelegate`)
```swift
@main final class App: DesktopDelegate {
    static func main() {
        // Configure BEFORE run():
        Desktop.shared.applicationID = AppIdentity.appID          // required by Secrets & isSingleInstance
        Desktop.shared.urlSchemes = AppIdentity.urlSchemes        // auto-registered on Windows in run()
        Desktop.shared.documentTypes = AppIdentity.documentTypes.map(DocumentType.init)  // same; needs applicationID
        Desktop.shared.userSettings = UserSettings(
            appKit: .init(),
            win32: .init(company: "Acme", application: "App"),
            linux: .init(directory: "acme-app")
        )
        Desktop.shared.delegate = App()                           // STRONG reference
        Desktop.shared.run()                                      // -> Never
    }
    func didFinishLaunching() { Desktop.shared.attach(MainWindow()) }
}
```
- `DesktopDelegate` (`@MainActor AnyObject`, all methods have defaults): `didFinishLaunching()`, `shouldTerminate() async -> Bool`, `willTerminate()`, `shouldReopen(hasVisibleWindows: Bool) -> Bool`, `open(urls: [URL])` (files of `DocumentTypes`, URLs of `URLSchemes`; at launch, BEFORE `didFinishLaunching()`), `isSingleInstance: Bool` (Win/Linux), `menuBar: MenuBar?` (default `.standard` on macOS, `nil` on Win/Linux), `didChangeAppearance(to: Appearance)` (before each window's), `didRespond(to: UserNotificationResponse)`, `didFailToRegister(_: Hotkey, error: HotkeyError)` (a global hotkey that doesn't work).
- **Termination order:** every attached window's `shouldClose()` → delegate's `shouldTerminate()` → any `false` cancels. Tool windows (`WindowConfiguration.tool`) and status-item windows do NOT count toward `terminatesAfterLastWindowClosed` (default `true`) and close with the app.
- `Desktop.shared.run(prewarmsWebView: Bool = true)`: on macOS and Linux, starts WebKit's web process before the first window is attached (on macOS, before AppKit) so the first page is ready sooner; on Windows, starts WebView2. Pass `false` in an app that opens no window at launch (menu-bar app).
- `Desktop.shared`: `attach(_:)` / `attach(_:in: WebProcessGroup)`, `makeWebProcessGroup()`, `detach(_:)`, `openExternally(_:)`, `updateMenuBar()`, `terminate()`, `showsDockIcon` (macOS), `standardTexts` (set before `run()` for localization), `appearance` (`Appearance`: `.light`/`.dark`, `@nonexhaustive`, so a `switch` needs `@unknown default`; the page needs none of it, CSS `prefers-color-scheme` already follows the system).

## 3. `Window` Subclasses & `WindowConfiguration`
Lifecycle: `Detached` → `Desktop.shared.attach(w)` → `Attached` (native window hidden, `didAttach()`, loads `page`) → `didLoad()` (calls `show()` by default!) → `Visible` → `close()` → `didClose()` → `Detached` (Swift state retained; re-attachable).

- **Required override:** `open var page: any Page { get }` (omitting is a programming error). Call `updatePage()` to re-read `page` (compares via `AnyHashable`; skips reload if equal).
- **Size & Position:** `size` = content area (no title bar); `size: nil` auto-fits content once before `didLoad()` (min 200×100, clamped to screen/max). `position` = top-left from main screen top-left (`WindowPosition`: `.cascade`, `.center`, `.topLeft(margin:)`, `.beside(win, .rightTop, spacing: 8)`, `.point(Point)`).
- **Events (`override`):** `didAttach()`, `didLoad()` (runs on EVERY reload—override to keep hidden), `didResize(to:)`, `didMove(to:)`, `didMinimize()`, `didMaximize()`, `didRestore()`, `didEnterFullScreen()`, `didExitFullScreen()`, `didGainFocus()`, `didLoseFocus()`, `mouseDidEnter()`, `mouseDidLeave()`, `didChangeLocation(to:)`, `didChangeAppearance(to:)`, `didReachCallback(_:)`, `didDropFiles(_:on:)`, `didDropImage(_:type:on:)`, `shouldClose() async -> Bool` (user close/quit only; `close()` skips it), `didClose()`.
- **Actions:** `show()`, `hide()`, `activate()`, `minimize()`, `maximize()`, `restore()`, `enterFullScreen()`, `exitFullScreen()` (async: read `isFullScreen` in the events, not right after; it also counts as `isMaximized`; no effect with `.resizable(false)`; give the user a way out, no key leaves it on every platform), `close()`, `requestAttention(_:)`, `cancelAttentionRequest()`, `updateMenuBar()`, `updateHotkeys()`, `updatePage()`, `invalidateShape()`.
- **`WindowConfiguration`** (immutable after `init`):
  - Presets: `.normal`, `.tool`, `.tool(hud:)`, `.tool(owner:hud:)`.
  - Modifiers (return copy; last wins): `.minimumSize(_:)`, `.maximumSize(_:)`, `.resizable(_:)`, `.minimizable(_:)`, `.closable(_:)`, `.floating(_:)`, `.transparent(_:)` (clears `backgroundColor` and `systemBackdrop`), `.systemBackdrop(.mica | .micaAlt | .acrylic)` (Windows 11 22H2+ only; also removes the page's background, so keep `html`/`body` transparent), `.backgroundColor(_:)` (avoids white flash; alpha ignored), `.inspectable(_:)` (default `true` in debug, `false` in release), `.acceptsFileDrops(_:)`, `.frameless(_:)`, `.icon(png:)`, `.appKit { ... }`, `.win32 { ... }`, `.gtk { ... }`.
  - For native overlays, `WindowShape`, `StatusItem`, `PrintDialog`, `ShareSheet`, Linux THP, and full per-OS sub-structs, read [references/platform-apis.md](./references/platform-apis.md).

## 4. Bridge Macros & Serialization Contract

| Macro | Signature / Placement Rules | Type Constraints | Options |
|---|---|---|---|
| `@Exposed(_ path: String? = nil)` | Class inheriting `Window`. Path relative to Swift file (`"../Web/W.ts"`) or emit root (`"/FrontendSource/src/W.ts"`). Same path merges windows into one file. Omit path for base classes/untyped windows. | — | Non-empty file string literal, `/` separators. |
| `@Tell(_ name: String? = nil, emit: TellEmission = .onChange)` | Stored `var` in `@Exposed` class body. No `static`, `lazy`, `weak`, or accessors. | `Encodable`; also `Equatable` if `.onChange`. | `.onChange` \| `.always` (use `.always` for streams/events). |
| `@Invocable(_ name: String? = nil, arguments: JavaScriptArguments = .positional)` | Sync `func` in `@Exposed` class body. No `async`, generic, `static`, `inout`, variadic, or default args. | Params `Decodable`; return `Encodable` (or `Void`). | `.positional` \| `.object`. Overloads MUST specify distinct JS names. |
| `@Ask(_ name: String? = nil, arguments: JavaScriptArguments = .positional, timeout: TimeInterval? = 10)` | Bodyless `func` in `@Exposed` class body. MUST be `async throws(AskError) -> T` (non-`Void`). Same param exclusions. | Params `Encodable`; return `Decodable`. | `timeout: nil` = no timeout; macOS 13+ accepts `Duration`. |

- **`AskError`:** `.noAnswer`, `.timeout`, `.cancelled` (navigation/close/task cancel), `.failed(type:message:)` (JS handler threw/rejected), `.protocolError(String)` (release-only fallback for invalid answer/no bridge).
- **JS names:** Valid JS identifier, not reserved word, unique across class AND inheritance hierarchy (superclass collision traps on first runtime use). Parameter JS keys use external label, or internal name if `_`.

### Swift ↔ JSON / TypeScript Mapping (Strict `JSONEncoder`/`JSONDecoder`)
| Swift | TS Generated | Wire Notes / Pitfalls |
|---|---|---|
| `String`, `Character`, `Substring`, `Date`, `URL`, `UUID`, `Data` | `string` | `Date`: ISO-8601 ms; `Data`: Base64 |
| `Int*`, `UInt*`, `Float`, `Double`, `CGFloat`, `Decimal` | `number` | `Double` `NaN`/±∞ = programming error. `Decimal` loses precision in JS → use `Int` cents or `String`. **Integers beyond ±(2^53 − 1)** (64-bit IDs, `Int.max`) may silently become other integers in JS → ALWAYS declare large numbers as `String` (`String(id)` out, `Int64(text)` in). In debug builds they are programming errors in both directions (also a whole `Decimal` sent from Swift); release builds don't check. |
| `Bool` | `boolean` | Strict decoding: `0`/`1` rejected |
| `T?` | `T \| null` (struct/enum field: `k?: T`) | Struct/enum `nil` omitted on encode (`undefined` in JS). `@Invocable` accepts `null` or omission; `@Ask` omits `nil` (`undefined`). |
| `[T]`, `Set<T>`, `ContiguousArray<T>`, `ArraySlice<T>` | `readonly T[]` | — |
| `[String: T]`, `[Int: T]` | `{ readonly [key: string]: T }` | **ONLY** `String` or `Int` keys (`Int64`/`UInt8` etc. rejected!) |
| `enum` (`String`/`Int` rawValue) | Literal union (`"a" \| "b"`, `0 \| 1`) | Raw-less/payload-less enums rejected |
| `enum` (associated values, synth `Codable`) | Union of 1-key objects (`{ readonly c: { readonly _0: T } }`) | Narrow with `"case" in val`; unlabeled payload keys are `_0`, `_1`; empty case `{}`; prefer labeled payloads |
| `struct`/`class` (synth `Codable`, generics OK) | `interface` (honors `CodingKeys`) | Custom `encode(to:)`/`init(from:)`, `lazy` props rejected |
| Nested `Outer.Inner` | `OuterInner` | Collisions with top-level types rejected |

- **Generator is syntax-only:** All referenced types and superclasses MUST be in scanned input files (declare local `Codable` DTOs for external module types). Unannotated `@Tell` infers only literals, homogeneous non-empty array/dict literals, or `Type(...)` init calls (`.case` and `[]` require explicit type annotation).
- **Disallowed in generator:** protocols, `any`/`some`/`Any`/`AnyObject`/`Void`/`Never`, tuples, functions, generic `typealias`.

## 5. Pages, CSP, Frontend Contract & DOM Attributes
| Page Type | Origin / Serving | Bridge (`be.js`) | CSP Header | Notes |
|---|---|---|---|---|
| `LocalPage(index:queryItems:overrides:)` | `be://be.localhost` (Win: `https://be.localhost`) | Yes | Default | Serves `index` dir + subdirs; 403 on `..`/symlink escape; `Range` 206 ≤1 MiB |
| `CassettePage(embedded:\|_:, index:queryItems:overrides:)` | Same | Yes | Default | Parallel off-main-actor LZ4 decompression; `overrides:` runs on main actor first |
| `LiteralPage(html:queryItems:overrides:)` | Same | Yes | Default | Root `/` only; 404 elsewhere |
| `ExternalPage(url:)` | Server's origin | Yes | **None** | Dev only (Vite HMR); logs warning in release |
| `WebSitePage(url:callback:)` | Third-party `http(s)` | **No** | **None** | Main frame navigates freely; hitting `callback` cancels load & calls `didReachCallback(_:)` |
| Custom `Page` protocol | `be://be.localhost` (`https://` Win) | Yes | Default | Implement `startPath`, `startQueryItems`, `response(to:)` (strict Range/status rules) |

- **Default CSP:** `script-src 'self'; object-src 'none'; base-uri 'self'` (blocks inline `<script>`, inline `onclick=`, `eval`, external scripts; override/clear via `Window.contentSecurityPolicy`). Always use relative asset URLs.
- **Navigation containment:** External links (`http`/`https`/`mailto`) auto-open in system browser/mail; `target="_blank"`/`window.open` never spawn webviews.
- **Generated TS/JS module:** Exports frozen object `W` (`W.ready`, `W.state`, `W.listen(k, cb) -> unsub`, `W.answer(k, fn) -> unsub`, `W.<method>(...) -> Promise<R>`), `WState`, `WAnswers`, and referenced types. `W.listen` fires synchronously if value exists + on every change (fits React `useSyncExternalStore(cb => W.listen("k", cb), () => W.state.k)`). Only 1 `answer` handler per question name (duplicate throws `TypeError`).
- **DOM attributes:**
  - Frameless drag: `data-be-drag` (interactive controls auto-exempt; opt out subtrees with `data-be-drag="false"`).
  - File/image drops (requires `.acceptsFileDrops(true)`): `data-be-drop="zoneName"`; style hover with `[data-be-drop-active]`. Paths/bytes stay in Swift (`didDropFiles`/`didDropImage`).

## 6. Native OS Surfaces (Invoked From Swift Only)
- **Menus:** `@MenuBarBuilder`/`@MenuBuilder` value types (`MenuBar`, `Menu`, `MenuItem`, `KeyboardShortcut` where `.command` = ⌘ on macOS / Ctrl on Win/Linux). Call `window.updateMenuBar()` / `Desktop.shared.updateMenuBar()` after state changes. `&` marks Win/Linux mnemonic (stripped on macOS).
- **Hotkeys** (shortcuts without a menu item): `Hotkey("show", description: "Show the machine", shortcut: KeyboardShortcut("v", modifiers: [.command, .shift])) { … }`. `override var hotkeys: [Hotkey]` in a window works while it has the focus (re-read with `updateHotkeys()`; the menu bar wins, so never repeat one of its shortcuts); `Desktop.shared.globalHotkeys = […]` works from any application. For a shortcut in both, the window's action runs (most recently focused window that has it, even hidden), else the global's. Failures reach `DesktopDelegate.didFailToRegister(_:error:)`: `.taken` (Windows only), `.noKey`, `.denied`/`.unavailable` (Linux portal, where the user may choose other keys), `.failed`. Outside a Flatpak, GNOME REQUIRES a valid `applicationID` and an installed `<applicationID>.desktop` (`~/.local/share/applications`); otherwise every global hotkey ends in `.failed`, as with `swift run`.
- **Dialogs** (1 active per window at a time; concurrent calls ignored as cancelled; spawn in `Task` from `@Invocable`):
  - `await window.present(FileDialog.openFile.types([FileType("PNG", extensions: ["png"])]))` (presets: `.openFile`→`URL?`, `.openFiles`→`[URL]`, `.openDirectory`→`URL?`, `.openDirectories`→`[URL]`, `.saveFile(name:)`→`URL?`; also on `Desktop.shared`).
  - `await window.present(ModalDialog(...))` (requires visible window; last `ModalDialogAction` = primary/Return; at most one `.cancel()` = Escape/dismiss; `.acknowledgement(...)`, `.binaryOption(...)`).
- **Persistence:**
  - `Desktop.shared.userSettings["k"] = .bool(true)` (cases: `bool`, `int`, `double` [finite], `string`, `strings`, `data`; configure before use; keys case-insensitive unique).
  - `try await Desktop.shared.secrets.set(token, for: "oauth.refresh")` (OS keychain/Credential Manager/Secret Service; requires `Desktop.shared.applicationID`; keys `[a-z0-9._-]+`; max `Secrets.maximumSize` = 2560 bytes).
- **Notifications:** `try await Desktop.shared.notifications.post(UserNotification(id: "export", title: "Done", body: "…", actions: [UserNotificationAction(id: "show", title: "Show")], userInfo: ["path": path]))`; same `id` replaces; `remove(_:)`, `removeAll()`, `requestPermission()`. Clicks reach `DesktopDelegate.didRespond(to:)` (`response.action`: `.open` / `.button(id)`), even after a relaunch on macOS/Windows; on Linux only while the app runs. Requires `Desktop.shared.applicationID`; max 5 actions; on macOS needs a bundle (`swift run` throws `UserNotificationError.unavailable(.notBundled)`).
- **Clipboard:** `Clipboard.shared` (`text()`, `pngImage()`, `fileURLs()` async; `setText`, `setPNGImage`, `setFileURLs`, `clear`; usable only after `run()`; `text()`/`pngImage()` return `nil` while files are on clipboard).
- **Logging:** `SDLogger(subsystem:category:minimumLevel:sinks:)` (`.console`, `.file(URL)`, `.array(SDLoggerLogArray)`). Never `print`.
- **OAuth (`LoopbackRedirect`):** Noncopyable `let listener = try LoopbackRedirectListener(path: "/cb")` → `Desktop.shared.openExternally(authURL)` → `let url = try await listener.waitForRedirect(respondingWith: html, timeout: 120)` (consumes listener & closes socket).

## 7. Headless Testing (`SwiftDuetTesting` + `SwiftDuetTestPagePlugin`)
Test target needs dependency `SwiftDuetTesting` + plugin `SwiftDuetTestPagePlugin`.
```swift
@MainActor @Test func buyRequiresCredit() throws {
    let page = try TestPage(for: VendingWindow()) // unattached, non-WebSitePage; installs ProgrammingErrors.reporter
    #expect(try page.state.credit == 0)
    #expect(throws: BeError(type: "PurchaseError", message: "notEnoughMoney")) { try page.invoke.buy(.cola) }
}
```
- **Namespaces:** `page.state.<prop>`, `page.history.<prop>`, `page.invoke.<fn>(...)`, `page.answer.<ask> { ... }`, `page.question.<ask>()` (reserve `TestQuestion` BEFORE triggering async work → `let args = try await q.asked()`, `q.answer(val)`, `q.fail(type:message:)`, `q.expire()`).
- **Async & lifecycle:** `try await page.wait(timeout: 5) { try $0.done }`, `page.reload()`, `page.failNavigation()`, `page.disconnect()`, `page.expireAll()`.
- **Scope limits:** Tests the real JSON bridge contract only (not `show()`, `close()`, or native dialogs). Types in exposed members must be ≥ `internal` (not `private`/`fileprivate`).
