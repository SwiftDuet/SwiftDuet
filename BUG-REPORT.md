# SwiftDuet & Cassette Bug Report

Audit of `Sources/SwiftDuet` (including `Sources/BeScript` and `Sources/MIMETypes`) and the Cassette libraries (`Sources/Cassette`, `Sources/CassetteFormat`, `Sources/CassetteRegistry`, `Sources/CassetteWriting`, `Sources/CassettePacking`).

## Summary

| Area | High | Medium | Low | Total |
| :--- | :---: | :---: | :---: | :---: |
| Cassette Libraries | 2 | 3 | 3 | 8 |
| SwiftDuet Core & Bridge | 1 | 2 | 2 | 5 |
| SwiftDuet Application Layer | 5 | 4 | 4 | 13 |
| macOS (`AppKit` & `AppleWK`) | 3 | 2 | 2 | 7 |
| Linux (`GTK` & `WebKitGTK`) | 2 | 4 | 1 | 7 |
| Windows (`Win32` & `WebView2`) | 1 | 4 | 2 | 7 |
| **Total** | **14** | **19** | **14** | **47** |

## Approved Design Decisions

The following design decisions were approved for the fixes below:

1. **MIME determinism (#5):** Keep `MIMEType.known` deterministic for `CassetteWriter` (preserving reproducible builds) and add `.zst`, `.7z`, `.bz2`, `.xz`, and `.rar` to `MIMEType.known`. `UTType` fallback may remain only for live local serving if desired.
2. **Dialogs on macOS `StatusItem` windows (#29):** Fall back to standalone/modal presentation when `!window.window.isVisible` (matching `NativeFileDialog`).
3. **Concurrent `⌘Q` vs. `⌘W` (#19):** Return `false` immediately from `Desktop.shouldTerminate()` when a window is already asking to close (or coalesce onto the in-flight task).
4. **Shortcut collision detection (#22):** Normalize shortcuts to the current platform's equivalents before checking for duplicates.
5. **`WindowPosition.Kind.beside` ownership (#20):** Hold the reference `Window` weakly via a wrapper box, falling back to `.automatic` if it is deallocated before placement.
6. **`AppleWK/PrintWebView` navigation policy (#31):** Allow same-origin navigations (`Origin(url) == source.origin`), matching Windows `PrintWebView2` and Linux `PrintWebKitView`.
7. **Misplaced known tags in `CassetteReader` (#2):** Reject known tags placed in the wrong scope (both critical and non-critical); only truly unrecognized non-critical tag IDs are skipped as forward-compatibility extensions.

---

## Cassette Libraries

### 1. [High] Non-atomic destination replacement can delete existing cassettes and directories
- **Location:** `Sources/CassetteWriting/CassetteWriter.swift:265-268`
- **Root cause & impact:** `write(_:to:)` calls `FileManager.default.removeItem(at: destination)` before `moveItem(at: partial, to: destination)`.
  - If `moveItem` fails (or the process exits between the two calls), the previous cassette is already deleted and the `catch` block deletes `partial`, violating the documented guarantee (*"a failure leaves the one before"*).
  - Because `fileExists(atPath:)` returns `true` for directories, passing an existing directory as `destination` recursively deletes it.
  - If `destination` is a broken symlink, `fileExists` returns `false` and `moveItem` fails with file-exists.
- **Fix:** Verify `destination` is not a directory (using `lstat`/resource values), and atomically replace `destination` with `partial` (`rename` on POSIX, `MoveFileExW(..., MOVEFILE_REPLACE_EXISTING)` on Windows, or `replaceItemAt` with appropriate handling).
- **Status:** ✅ Fixed. New `FileReplacement.move(_:to:)` in `CassetteFormat` (shared with the extractor, #3) refuses a directory at the destination (checked without following symlinks) and replaces it in one step with `rename(2)` or `MoveFileExW(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)`; a symlink, broken or not, is replaced itself. Tests: `neverReplacesADirectory`, `replacesASymbolicLinkToNothing`. PathWorks doesn't apply: the bug is about file-system operations, not path text.

### 2. [High] Misplaced known tags are silently accepted inside `header` and `entry`
- **Location:** `Sources/CassetteFormat/CassetteReader.swift:74-79`, `94-99`, `189-207`
- **Root cause & impact:** `fields(of:in:named:)` maps `field.tag` through the single flat `CassetteTag` enum containing tags from every hierarchy level. Any known tag from another scope—even critical ones like `.data` (`0xC003`), `.entry` (`0x4201`), or `.path` (`0x4301`) inside `header`, or `.header` (`0x4001`), `.version` (`0x4102`), or `.table` (`0xC002`) inside `entry`—succeeds `CassetteTag(rawValue:)`, bypasses `skip()`, and is silently ignored. Inside `table` (lines 74–79), misplaced non-critical tags like `.checksum` (`0x0307`) are silently skipped; after `data` (lines 94–99), misplaced known tags such as `.path` emit a misleading `"a second path record"` error.
- **Fix:** Validate each scope (`top-level`, `header`, `table`, `entry`) against its own allowed tag set. Reject any known `CassetteTag` appearing in the wrong scope as malformed (per Decision #7), and only skip truly unrecognized non-critical tag IDs.
- **Status:** ✅ Fixed. `CassetteTag.parent` says which record each tag belongs in; `fields(of:_:in:named:)` takes the parent it reads, and `skip(_:in:)` now refuses any known tag as malformed (*"… has a path record, which belongs elsewhere"*), so the header, the table, the entries and the records after the data all refuse misplaced known tags, critical or not. A second top-level record after the data keeps its *"second … record"* message. `Cassette.md` (sections 7.2 and 7.8) says so. Tests: twelve new cases in `malformed`.

### 3. [Medium] Corrupted entries leave empty or corrupt files on disk on extraction failure
- **Location:** `Sources/CassetteFormat/CassetteExtractor.swift:44-74`
- **Root cause & impact:** `createFile(atPath:contents:nil)` runs before decompression or CRC-32 verification. For `.lz4` entries, decompression failure or checksum mismatch leaves a 0-byte file on disk (clobbering any prior file when `replacing: true`). For `.stored` entries, unverified chunks are written to disk before CRC verification at line 60 and are not removed on failure.
- **Fix:** Write extracted content to a temporary file in the target directory (or buffer/verify before creating the destination file), verify CRC-32, and only move into place on success; remove the temporary file on any error.
- **Status:** ✅ Fixed. Each file is written to a `.<name>.<UUID>.partial` file beside its place, checked, and only then moved into place with `FileReplacement.move(_:to:)` (#1); the partial file is removed on any error. Test: `unpackingADamagedFileLeavesTheOneThere`.

### 4. [Medium] Dictionary builder skips self-compressible files even when the dictionary is empty
- **Location:** `Sources/CassetteWriting/CassetteWriter.swift:352-356`
- **Root cause & impact:** `dictionary(of:)` executes `if let block = compressor.compress(sample, dictionary: dictionary), block.count < sample.count / 2 { continue }` without checking `!dictionary.isEmpty` or comparing against self-compression. Because LZ4 compresses `sample` against both `dictionary` and itself, any file whose first 256–4096 bytes compress below 50% on their own (e.g., repetitive HTML/CSS/JS/JSON) is skipped even at `position == 0`, which can leave the dictionary empty for highly similar files.
- **Fix:** Skip the dictionary-effectiveness check when `dictionary.isEmpty`, or compare `compress(sample, dictionary: dictionary)` against `compress(sample)` (without a dictionary) to measure actual dictionary gain.
- **Status:** ✅ Fixed. Both: the first start always goes in, and a later one is left out only when it compresses against the dictionary to less than half of what it compresses to on its own. `Cassette.md` (section 7.6) updated. Test: `filesThatCompressWellOnTheirOwnShareADictionaryToo` (failed before the fix).

### 5. [Medium] Platform-dependent MIME lookup breaks reproducibility and compresses pre-compressed archives on Linux/Windows
- **Location:** `Sources/MIMETypes/MIMEType.swift:130-142`, `Sources/CassetteWriting/CassetteWriter.swift:52-56`
- **Root cause & impact:** On Apple platforms, `MIMEType.forExtension` falls back to `UTType(filenameExtension:)` (LaunchServices database, machine-dependent and absent on Linux/Windows), breaking `Cassette.md`'s reproducible-build guarantee. Additionally, `CassetteWriter.compressedTypes` lists `application/zstd`, `application/x-7z-compressed`, `application/x-bzip2`, `application/x-xz`, and `application/vnd.rar`, but `MIMEType.known` omits `.zst`, `.7z`, `.bz2`, `.xz`, and `.rar`, so on Linux/Windows they become `application/octet-stream` and get LZ4-compressed instead of stored.
- **Fix:** Add `.zst`, `.7z`, `.bz2`, `.xz`, and `.rar` to `MIMEType.known`, and use only the deterministic `MIMEType.known` lookup inside `CassetteWriter` (per Decision #1).
- **Status:** ✅ Fixed. The five archive extensions are in `MIMEType.known`, and `MIMEType.forExtension(_:consultsSystem:)` lets `CassetteWriter.sources` skip `UTType` (`consultsSystem: false`); `LocalPage` and `Page` still use it for live serving. `Cassette.md` (section 7.4) updated. Test: `mimeTypesDontDependOnTheMachine`.

### 6. [Low] `CassettePage.init` rejects non-NFC `index` paths despite normalization-insensitive lookup
- **Location:** `Sources/Cassette/CassettePage.swift:100-102`
- **Root cause & impact:** `Cassette.entry(at:)` supports NFD-to-NFC lookups via Swift string equality, but `CassettePage.init` checks `CassetteFormat.isValidPath(index)`, which rejects NFD strings and fires `programmingError` (trapping in debug builds).
- **Fix:** Normalize `index` with `.precomposedStringWithCanonicalMapping` before validating with `CassetteFormat.isValidPath`, or validate structural rules on the canonical form.
- **Status:** ✅ Fixed. The private `CassettePage.init(cassette:index:queryItems:)` normalises `index` to form C before checking it, and keeps that form, so an index file named in form D is the same page. Test: `indexFilesInAnotherNormalisationFormAreTheSame`.

### 7. [Low] `#embed` filename validation misses C23 header-name UB sequences
- **Location:** `Sources/CassetteWriting/CassetteCSource.swift:23-27`
- **Root cause & impact:** Only rejects `"`, `\`, and control characters. Under C23 §6.4.7, `//`, `/*`, and `'` inside `#embed "..."` are undefined behavior.
- **Fix:** Reject filenames containing `'`, `//`, or `/*`.
- **Status:** ✅ Fixed. `CassetteCSource.text(name:cassetteFileName:)` also refuses a file name with `'`, `//` or `/*`. Test: `writesTheCSourceThatEmbedsTheCassette`.

### 8. [Low] Conflicting file/directory path prefixes (`"a"` and `"a/b"`) are accepted by the reader
- **Location:** `Sources/CassetteFormat/CassetteReader.swift:101-162`, `Sources/Cassette/CassettePage.swift:174-189`
- **Root cause & impact:** A hand-crafted cassette containing both `"a"` and `"a/b"` passes validation. A `CassettePage` with `index: "a/b"` then serves `"a"` (outside directory `"a/"`) on requests for `"/"`, and `CassetteExtractor.extract(..., replacing: false)` passes pre-flight checks before failing mid-extraction when creating directory `"a"` over file `"a"`.
- **Fix:** Reject path prefix collisions (where one entry's path is a directory prefix of another) in `CassetteReader` (and `CassetteWriter`).
- **Status:** ✅ Fixed. New `CassettePaths` in `CassetteFormat` takes the paths in the table's order (a path always comes before those inside it) and finds one that is a directory of a later one; `CassetteReader` refuses such a cassette as malformed and `CassetteWriter.write(_:to:force:)` refuses such sources. `Cassette.md` (sections 7.4 and 7.8) says so. Tests: two new cases in `malformed`, `refusesASourceInsideAnotherSourcesPath`.

---

## SwiftDuet Core & Bridge

### 9. [High] `answerQuestion` in `be.js` can trigger `programmingError` or permanently hang `@Ask`
- **Location:** `Sources/BeScript/be.js:256-282` (minified in `Sources/SwiftDuet/Bridge/BeScript.swift:25`)
- **Root cause & impact:**
  - If a JS `be.answer` handler returns a function, `Symbol`, or an object whose `toJSON()` returns `undefined`, `value !== undefined` passes, so `JSON.stringify({ t: "answer", id, ok: value })` omits `"ok"` and sends `{"t":"answer","id":1}`, triggering `programmingError` in Swift.
  - If the handler throws `Object.create(null)` or an object whose `toString()` throws, `String(error)` inside `errorFields(error)` throws inside the `catch` block with no outer handler; `postMessage` is never called and Swift's `@Ask` hangs until timeout (or forever if `timeout: nil`).
  - If an `Error` instance has `name` or `message` overridden to `undefined` or a non-string, `JSON.stringify` omits or mis-types `"type"`/`"message"`, triggering `programmingError`.
- **Fix:** Serialize `value` carefully (explicitly check if `JSON.stringify(value)` is `undefined` and convert to `null` or an error, and catch `JSON.stringify` throws such as circular structures / `BigInt`), coerce `error.name` / `error.message` safely to strings inside a `try/catch` in `errorFields`, and guard the `catch` block so a well-formed error reply is always posted. Regenerate `BeScript.swift` via `Sync.py`.
- **Status:** ✅ Fixed. `answerQuestion` serialises the value on its own and makes a `TypeError` of one that JSON can't hold (a function, a symbol, `toJSON()` giving `undefined`), as it already did of a circular structure or a `BigInt`; `errorFields` never throws (new `textOf` describes a value that `String` can't convert) and gives a name or message that isn't a string as `Error` or as text. `BeScript.swift` regenerated with `Sync.py`. Test: `swiftAsksThePage` (macOS `WebViewTests`) asks four such questions.

### 10. [Medium] `Bridge.start(_:_:timeout:)` sends the message before recording the question
- **Location:** `Sources/SwiftDuet/Bridge/Bridge.swift:189-193`
- **Root cause & impact:** `send(question.message)` runs before `questions[id] = question`. If `send` synchronously re-enters `receive` (delivering an answer), `close()`, or `navigationStarted()`, `questions[id]` is not yet present; the event is dropped and line 193 inserts an orphaned question whose continuation hangs forever.
- **Fix:** Insert `questions[id] = question` (with `isSent = isReady`) *before* calling `send(question.message)`.
- **Status:** ✅ Fixed. `Bridge.start(_:_:timeout:)` keeps the question, with `isSent = isReady`, before sending it. Test: `anAnswerGivenWhileTheQuestionIsSentIsTaken` (failed before the fix).

### 11. [Medium] Signed integer underflow trap on negative `ContentRange.part` length
- **Location:** `Sources/SwiftDuet/Serving/SchemeResponse.swift:159`
- **Root cause & impact:** `guard offset >= 0, offset <= (length ?? .max) - count` traps with signed integer underflow if a custom `Page` returns `.part(body, at: 0, of: Int.min, mimeType: ...)` with `count > 0` instead of returning a `problem` string.
- **Fix:** Check `length >= count` (e.g., `guard offset >= 0, let total = length ?? .max, total >= count, offset <= total - count`) before subtracting.
- **Status:** ✅ Fixed. `SchemeResponse.problem(of:for:)` checks that the whole length is at least the part's before subtracting, so a negative or too short length is a problem, not a trap. Test: three new cases in `responsesThatDontFitTheRange`.

### 12. [Low] `be.listen` leaks the listener if its immediate callback throws
- **Location:** `Sources/BeScript/be.js:364-367`
- **Root cause & impact:** `set.add(listener)` runs before `if (name in state) listener(state[name])`. If `callback` throws during that immediate call, the exception escapes `be.listen`, so the caller never receives the unsubscribe function while `listener` remains permanently registered.
- **Fix:** Remove `listener` from `set` in a `catch` block (or invoke the initial callback before adding to `set`, handling re-entrant updates safely) and rethrow.
- **Status:** ✅ Fixed. `be.listen` reports a throw of the first call, with the current value, as `notify` does for later ones, and returns the function that stops the listener, which stays registered; its JSDoc says so. `BeScript.swift` regenerated. Test: `aListenerThatThrowsAtOnceCanStillBeStopped` (macOS `WebViewTests`).

### 13. [Low] `Range` header parser accepts combining-mark digits and maps them to `Int.max`
- **Location:** `Sources/SwiftDuet/Serving/PageRange+Header.swift:45-48`
- **Root cause & impact:** Swift `Character` range checks use Unicode collation, so `"0\u{0301}"` satisfies `("0"..."9").contains($0)`, fails `Int(text)`, and falls back via `?? .max` to `Int.max` instead of failing validation.
- **Fix:** Check ASCII digits on `utf8` bytes (`(UInt8(ascii: "0") ... UInt8(ascii: "9")).contains($0)`) or `unicodeScalars`.
- **Status:** ✅ Fixed. `PageRange.number(_:)` checks the ASCII digits on the text's bytes. Test: four new cases in `rangeHeadersAreRead` (two failed before the fix).

---

## SwiftDuet Application Layer

### 14. [High] Stale array index in `Desktop.detach(_ statusItem:)` can crash or detach the wrong `StatusItem`
- **Location:** `Sources/SwiftDuet/Application/Desktop.swift:345-351`
- **Root cause & impact:** Captures `index` before calling `statusItem.detachNative()`, which calls `adopt(nil)` → `Desktop.shared.detach(previous)` → user-overridable `previous.didClose()`. If `didClose()` detaches an earlier status item (or `statusItem` itself), `statusItems.remove(at: index)` crashes with index-out-of-range or removes a different live `StatusItem`.
- **Fix:** Remove `statusItem` from `statusItems` before calling `detachNative()` (or re-find its index by identity `===` before removing, guarding against re-entrant detachment).
- **Status:** ✅ Fixed. `Desktop.detach(_:)` removes the status item from `statusItems` before `detachNative()`, so a `didClose()` that detaches items finds the list already right, and detaching the same item again does nothing. Test: `aWindowThatDetachesAnotherItemWhenItClosesDetachesTheRightOne` (`DesktopTests`).

### 15. [High] Re-entrancy in `StatusItem.adopt(_:)` / `resolved()` corrupts state or updates torn-down native items
- **Location:** `Sources/SwiftDuet/Application/StatusItem/StatusItem.swift:171-187`, `216-265`
- **Root cause & impact:** `adopt(_:)` calls `Desktop.shared.detach(previous)` before clearing `previous.statusItem` and `shownWindow`, after `resolved()` has already cleared `isReading`.
  - If `previous.didClose()` detaches `self`, `adopt` does not re-check `native != nil` and attaches `newWindow` to a detached `StatusItem`, while `update()` / `attachNative()` continue calling `native.update(...)` on the removed `NativeStatusItem`.
  - If `previous.didClose()` calls `self.update()`, the nested call sees `shownWindow === previous` and attaches `newWindow`; when control returns, the outer call clears `shownWindow = nil` and hits the `newWindow.isAttached || newWindow.statusItem != nil` `programmingError`.
- **Fix:** Clear `shownWindow = nil` and `previous.statusItem = nil` *before* calling `Desktop.shared.detach(previous)`, keep a re-entrancy guard or re-check `native != nil` after detaching, and verify `self.native === native` before calling `native.update(...)`.
- **Status:** ✅ Fixed. `adopt(_:)` clears `shownWindow` before detaching the window before (which keeps its `statusItem` while it closes, and loses it afterwards only if no nested call gave it back), then stops if a nested call detached the item or adopted a window. The new `show(in:)`, used by `update()` and `attachNative()`, shows a reading only if the item is still attached to the same `NativeStatusItem` and no newer reading overtook it. Tests: `aWindowThatUpdatesItsItemWhenItClosesLeavesTheNewOne`, `aWindowThatDetachesItsItemWhenItClosesLeavesNoWindow` (`DesktopTests`; both failed before the fix).

### 16. [High] `MenuItemIdentities.allocate()` causes ID collisions at `0xEFFF` and prematurely evicts active IDs on wrap
- **Location:** `Sources/SwiftDuet/Application/Menu/ResolvedMenuBar.swift:401-418`
- **Root cause & impact:**
  - **Collision:** When `hasWrapped == true` and `0xEFFF` is in `taken`, `while taken.contains(next), next < Self.largest` stops at `0xEFFF` without checking `taken.contains(0xEFFF)` or wrapping, returning `0xEFFF` a second time and overwriting an active item in `ResolvedMenuBar.items` and `actions`.
  - **Premature eviction:** When `next > Self.largest`, `ids = ids.filter { used.contains($0.value) }` runs *mid-resolution*, deleting IDs of unchanged items later in the same menu bar and reassigning them starting from `1` to newly inserted items (routing in-flight clicks to the wrong action).
- **Fix:** Collect all existing active IDs (or retain `ids` until the resolution pass finishes and prune unused IDs at the end of the pass), and wrap `next` back to `1` when scanning past `Self.largest` with a bounded search across `1...Self.largest`.
- **Status:** ✅ Fixed. Once every identifier was given, `MenuItemIdentities.allocate()` takes the first from `next`, going round to 1 after `0xEFFF`, that neither this resolution nor the one before gave (or, failing that, that this one didn't), and `id(for:)` forgets only that identifier's old path, through a new map from identifiers to paths; nothing is pruned mid-resolution. More than `0xEFFF` items in one menu bar is a programming error. Test: `itemsStillShownKeepTheirIdentifiersWhenTheyRunOut` (failed before the fix).

### 17. [High] `Window.requestClose()` lacks attachment-identity guard and leaks `isAskingToClose` across detach/re-attach
- **Location:** `Sources/SwiftDuet/Application/Window.swift:1158-1179`, `1314-1326`
- **Root cause & impact:** If a window is closed and re-attached while `shouldClose()` is awaiting (e.g., `@Ask`), the cancelled `@Ask` resolves to `true` under `(try? await canClose()) ?? true`, and the stale `Task` calls `close()` on the newly re-attached window. Also, `detachNative()` does not reset `isAskingToClose`, blocking close requests on the new attachment while the old task is still pending.
- **Fix:** Capture `native` (or an attachment generation counter) in `requestClose()` and check `self.native === native` before setting `isAskingToClose = false` or calling `close()`; reset `isAskingToClose = false` in `detachNative()`.
- **Status:** ✅ Fixed. `requestClose()` keeps the native window it asked for and, when `shouldClose()` answers, does nothing unless the window still has it; `detachNative()` resets `isAskingToClose`. Test: `anAnswerToAnEarlierAttachmentDoesntCloseTheWindow` (new `DesktopTests/WindowClosingTests.swift`; failed before the fix).

### 18. [High] `Window.contentProcessDidEnd()` wedges hidden initial loads and hangs `@Ask` after restart exhaustion
- **Location:** `Sources/SwiftDuet/Application/Window.swift:1228-1257`
- **Root cause & impact:**
  - Newly attached windows have `native.isShown == false` until `didLoad()` calls `show()`. If the web content process crashes during initial load (e.g., another window in the same `WebProcessGroup` crashes the shared process), `contentProcessDidEnd()` sees `!native.isShown`, sets `reloadsWhenShown = true`, and never reloads—so `didLoad()` never fires and the window stays hidden, blank, and attached forever.
  - When `contentProcessRestarts.allowsRestart(...)` returns `false`, `reloadAfterContentProcessEnded()` returns without closing `bridge` (`contentProcessDidEnd()` only called `bridge?.navigationStarted()`, which leaves unsent questions waiting), so pending unsent and future `@Ask(timeout: nil)` calls hang forever.
- **Fix:** Reload immediately if the window is waiting for its initial load (`!hasShownOnce` / pending initial load) even when `!native.isShown`, and close `bridge` (`bridge = nil`) when the restart limit is exhausted.
- **Status:** ✅ Fixed. A new `isLoadingPage`, set whenever the window asks its native window to load and cleared in `pageDidLoad()`, makes `contentProcessDidEnd()` load the page again at once in a hidden window whose page hadn't finished loading (its `didLoad()` was coming anyway); and `reloadAfterContentProcessEnded()` closes the bridge (`bridge = nil`) when the restart limit is reached, so questions waiting end and new ones fail at once. Tests: `aHiddenWindowWhoseProcessEndsWhileItLoadsLoadsAgainAtOnce`, `aPageWhoseProcessEndsTooOftenClosesItsBridge` (macOS `WebViewTests`; both failed before the fix).

### 19. [Medium] Concurrent `shouldClose()` calls between `Desktop.shouldTerminate()` and `Window.requestClose()`
- **Location:** `Sources/SwiftDuet/Application/Desktop.swift:563-570`, `Sources/SwiftDuet/Application/Window.swift:1314-1326`
- **Root cause & impact:** `Desktop.shouldTerminate()` invokes `window.shouldClose()` without checking or setting `window.isAskingToClose`. Pressing `⌘Q` while a window's close prompt (`⌘W`) is open—or vice versa—runs `shouldClose()` twice concurrently on the same window.
- **Fix:** Check `window.isAskingToClose` in `Desktop.shouldTerminate()` and return `false` immediately if a close prompt is already active; set `isAskingToClose = true` around `shouldTerminate()`'s `await window.shouldClose()` as well (per Decision #3).
- **Status:** ✅ Fixed. `Desktop.shouldTerminate()` asks each window with the new `Window.shouldCloseForTermination()`, which returns `false` at once if the window is already being asked for a request to close it, and otherwise sets `isAskingToClose` while it asks, so a close request meanwhile is ignored (per Decision #3). `shouldClose()`'s documentation says so. Tests: `terminationDoesntAskAWindowThatsBeingAskedToClose`, `aRequestToCloseDoesntAskAWindowThatsBeingAskedForTermination` (`DesktopTests`; they failed before the fix).

### 20. [Medium] `WindowPosition.Kind.beside` strongly retains the target `Window`
- **Location:** `Sources/SwiftDuet/Application/WindowPosition.swift:73`, `Sources/SwiftDuet/Application/Window.swift:240`
- **Root cause & impact:** Unlike `WindowConfiguration`'s `weak var owner`, `.beside(Window, ...)` stores a strong reference in `Window.placement`. A parent holding a child configured with `.beside(self, ...)` forms a retain cycle (permanent leak if never attached or on Linux/Wayland where `native.position` is `nil`, and keeps closed reference windows alive while the child is open).
- **Fix:** Store the target `Window` inside a weak wrapper box and fall back to `.automatic` if the weak reference is `nil` at placement time (per Decision #5).
- **Status:** ✅ Fixed. `Kind.beside` holds a `WeakWindow`, a struct with a `weak var window`; a window whose reference was released before it's attached is cascaded, as it is without a position, without a programming error (per Decision #5, the default position being the cascade). `beside(_:_:spacing:)`'s documentation says so. Test: `aPositionBesideAWindowDoesntKeepItAlive`.

### 21. [Medium] `Window.initialOrigin(of:)` cascades ordinary windows from `StatusItem` windows
- **Location:** `Sources/SwiftDuet/Application/Window.swift:1117-1127`
- **Root cause & impact:** Line 1119 filters `$0 !== self && $0.isAttached` without `$0.statusItem == nil`. On macOS/Windows, the first ordinary window attached after a `StatusItem` window cascades from the status item's hidden/popover frame instead of centering.
- **Fix:** Add `&& $0.statusItem == nil` to the filter predicate.
- **Status:** ✅ Fixed. `initialOrigin(of:)` cascades only from an attached window that isn't a status item's. Not covered by a test: the cascade depends on the screen; checked by reading.

### 22. [Medium] Duplicate shortcut detection misses platform-equivalent shortcuts
- **Location:** `Sources/SwiftDuet/Application/Menu/ResolvedMenuBar.swift:144`, `321-327`
- **Root cause & impact:** `Resolver.shortcuts` compares raw `KeyboardShortcut` values, missing `.command` / `.control` / `[.command, .control]` equivalence on Windows & Linux, `.delete` / `.forwardDelete` on Windows & Linux, and `.delete` / `.backspace` on macOS.
- **Fix:** Normalize `KeyboardShortcut` to the current platform's effective modifiers/key before inserting into `Resolver.shortcuts` (per Decision #4).
- **Status:** ✅ Fixed. Each port gives `KeyboardShortcut.platformEquivalent` (macOS: `.backspace` as `.delete`; Windows and Linux: `.command`, `.control` or both as `.command`, and `.forwardDelete` as `.delete`), which `Resolver.checked(_:of:takesKeyFirst:)` keeps to find duplicates (per Decision #4). `KeyboardShortcut`'s documentation says so. Test: `shortcutsThatThePlatformDoesntTellApartAreTheSame` (Windows and Linux cases not run here).

### 23. [Low] `Window.readShape(for:)` fails to deduplicate `programmingError` for `NaN` shapes
- **Location:** `Sources/SwiftDuet/Application/Window.swift:1268-1281`
- **Root cause & impact:** `if shape != reportedImpossibleShape` is always `true` when `shape` contains `NaN` (`Double.nan != Double.nan`), spamming `programmingError` on every resize frame.
- **Fix:** Track the reported problem string (or compare with a `NaN`-aware equality / `reportedImpossibleProblem: String?`).
- **Status:** ✅ Fixed. `Window` keeps the reported problem (`reportedShapeProblem: String?`) instead of the shape, so a shape with a NaN is reported once until the window returns one that can be drawn, or one with another problem. Test: `aShapeWithANaNIsReportedOnce`.

### 24. [Low] Stale `measurePage` callback races with `size`, `updatePage()`, and detach
- **Location:** `Sources/SwiftDuet/Application/Window.swift:87-96`, `712-727`, `1292-1311`
- **Root cause & impact:** `fitsPageOnFirstLoad = false` is cleared before `measurePage` completes, and completion only checks `self.native === native`: an explicit `window.size = ...` set mid-measurement gets overwritten; `updatePage()` mid-measurement triggers a stale resize/`didLoad()` for the old page; detaching mid-measurement permanently disables first-load fitting on re-attach.
- **Fix:** Track a page/load generation token and whether `size` was explicitly set during measurement; only clear `fitsPageOnFirstLoad` once measurement succeeds (or reset on re-attach if never shown).
- **Status:** ✅ Fixed. A new `load(_:in:)` counts the loads (`pageLoads`); `pageDidLoad()` clears `fitsPageOnFirstLoad` only when a measurement arrives for the same native window and the same load, so one that arrives after a close or another load is dropped and the next load measures again, and it resizes only if no size was set meanwhile. Tests: `aWindowClosedWhileItsPageIsMeasuredFitsItWhenAttachedAgain`, `aSizeSetWhileThePageIsMeasuredWins` (macOS `WebViewTests`; both failed before the fix).

### 25. [Low] `windowsBeingDetached` stays set during `window.didClose()`
- **Location:** `Sources/SwiftDuet/Application/Desktop.swift:297-314`
- **Root cause & impact:** `defer { windowsBeingDetached.remove(id) }` runs after `window.didClose()`. If `didClose()` synchronously re-attaches and closes `window`, the inner `detach` sees `id` in `windowsBeingDetached` and returns early without detaching it.
- **Fix:** Remove `id` from `windowsBeingDetached` right before invoking `window.didClose()`.
- **Status:** ✅ Fixed. `Desktop.detach(_:)` removes the window from `windowsBeingDetached` once it's detached, right before `didClose()`, and on the early return, instead of in a `defer`. Test: `aWindowThatsAttachedAgainWhenItClosesCanCloseAgain` (`DesktopTests`; failed before the fix).

### 26. [Low] `UserSettingsFile.save()` replaces a dangling symlink with a regular file
- **Location:** `Sources/SwiftDuet/Application/UserSettings/UserSettingsFile.swift:123-145`
- **Root cause & impact:** When `settings.json` is a dangling symlink whose target does not exist yet, `resolvingSymlinksInPath()` returns the symlink path itself, and `data.write(to: destination, options: .atomic)` atomically renames over and destroys the symlink, contradicting the documented symlink-preservation behavior.
- **Fix:** Inspect `FileManager.default.destinationOfSymbolicLink(atPath:)` (following chains) to resolve the target path even when the target file does not exist yet, and write to that resolved target.
- **Status:** ✅ Fixed. `save()` writes to the new `UserSettingsFile.destination(of:)`, which follows the links one by one with `destinationOfSymbolicLink(atPath:)`, relative ones from the link's directory, up to 32 times, so a chain of links to a file that doesn't exist yet stays as it is. Test: `aLinkToAFileThatDoesntExistYetStaysOne` (failed before the fix).

---

## macOS (`Platforms/AppKit` & `Platforms/AppleWK`)

### 27. [High] `NativeWindow.setContentSize(_:)` shifts the top-left corner instead of anchoring it
- **Location:** `Sources/SwiftDuet/Platforms/AppKit/NativeWindow.swift:207-214`
- **Root cause & impact:** `NSWindow.setContentSize(_:)` anchors the **bottom-left** corner, shifting the top-left corner vertically whenever height changes—violating the doc comment (*"keeping its top-left corner in place"*) and diverging from Windows.
- **Fix:** Compute the new frame rect from `window.frameRect(forContentRect:)` preserving `oldFrame.maxY` (top) and `oldFrame.minX` (left), then call `window.setFrame(newFrame, display: true)`.
- **Status:** ❎ Not a bug. `NSWindow.setContentSize(_:)` keeps the top-left corner: a throwaway program on macOS 27, with a window hidden and then shown, went from the frame `(100, 300, 400, 332)` to `(100, 100, 300, 532)` for a content size of 300 × 500, its `maxY` staying 632. Nothing changed.

### 28. [High] `KeyboardShortcut.isPressed(by:)` steals Shift-modified non-letter shortcuts
- **Location:** `Sources/SwiftDuet/Platforms/AppKit/MenuBarRenderer.swift:202-220`
- **Root cause & impact:** `return !isLetter && flags == equivalent.modifiers.union(.shift)` matches Shift for all non-letter keys. Because arrow keys, `Tab`, `Return`, `Space`, `Delete`, `Escape`, `Home`, `End`, `PageUp`, `PageDown`, and `F1–F12` produce the same `charactersIgnoringModifiers` with or without Shift, menu shortcuts like `⌘←`, `⌘Tab`, `⌘Return`, `⌘Space`, or `⌘⌫` falsely intercept and swallow `⌘⇧←` (text selection), `⌘⇧Tab`, `⌘⇧Return`, `⌘⇧Space`, and `⌘⇧⌫`.
- **Fix:** Only allow Shift-tolerant matching for printable non-letter punctuation/symbol characters (excluding control characters, whitespace, and AppKit function keys `0xF700...0xF8FF`), or match `event.characters` against the target character when Shift is held.
- **Status:** ✅ Fixed. `isPressed(by:)` lets Shift be missing from the shortcut only for a `.character` key that isn't a letter, never for the keys of their own (arrows, Tab, Return, Space, ⌫, ⌦, Esc, Home, End, the pages and the function keys). Test: `eventsPressTheShortcuts` (macOS `AppKitMenuTests`; six new cases, all of which failed before the fix).

### 29. [High] Presenting `ModalDialog` or `PrintDialog` on a `StatusItem` window attaches a sheet to an invisible `NSWindow` and hangs
- **Location:** `Sources/SwiftDuet/Platforms/AppKit/NativeModalDialog.swift:93-117`, `Sources/SwiftDuet/Platforms/AppKit/NativePrintDialog.swift:129-140`
- **Root cause & impact:** A macOS `StatusItem` window is displayed in an `NSPopover`, so `native.isShown` is `true` while `native.window` (`NSWindow`) is never ordered on screen (`isVisible == false`). Unlike `NativeFileDialog.swift:118`, both `NativeModalDialog` and `NativePrintDialog` unconditionally pass `window.window` to `beginSheetModal(for:)` / `runModal(for:)`, attaching an invisible sheet to an offscreen window and permanently blocking `DialogPresenter` and the `await`ing task.
- **Fix:** Check `sheetWindow.isVisible` and fall back to standalone/modal presentation (`alert.runModal()` / `operation.run()`) when `!sheetWindow.isVisible` (per Decision #2).
- **Status:** ✅ Fixed. When the dialog's `NSWindow` is neither visible nor minimised, `NativeModalDialog` and `NativePrintDialog` put their sheet on a window of the new `SheetHost`: on the screen but transparent, without a frame, letting the mouse through, a third of the way down the main screen, closed when the dialog ends. That's the standalone presentation of Decision #2 without `runModal()` or `run()`, whose nested run loop the two files avoid because it would stop the main actor's other tasks. Test: `theAlertOfAWindowThatIsntOnTheScreenIsASheetOfOneThatIs` (macOS `ModalDialogTests`). How the sheet looks on the transparent window wasn't checked on screen.

### 30. [Medium] Right-click status-item menu action that clears `window` makes the status item permanently unclickable
- **Location:** `Sources/SwiftDuet/Platforms/AppKit/NativeStatusItem.swift:88-94`
- **Root cause & impact:** `click(_:)` sets `statusItem.menu = menuBar.menu`, runs `button?.performClick(nil)` (synchronously executing the chosen menu item's action), and unconditionally sets `statusItem.menu = nil`. If the action sets `window = nil` and calls `statusItem.update()` (setting `statusItem.menu = menuBar.menu` and `button.action = nil`), line 92 wipes `statusItem.menu = nil`, leaving both `menu` and `button.action` as `nil`.
- **Fix:** Only clear `statusItem.menu = nil` if the status item still has a window (i.e., `item?.hasWindow == true` / `button?.action != nil`).
- **Status:** ✅ Fixed. After the menu of a secondary click closes, `click(_:)` takes the menu away again only if the item, as `update(_:)` last left it, still has a window; an action that removed the window keeps the menu that `update(_:)` set. Not covered by a test: the menu's tracking loop can't run in one; checked by reading.

### 31. [Medium] `PrintWebView` rejects pages whose URL normalizes (trailing slash) or redirects
- **Location:** `Sources/SwiftDuet/Platforms/AppleWK/PrintWebView.swift:74-80`
- **Root cause & impact:** `let isPage = navigationAction.targetFrame?.isMainFrame == true && url == source.url` uses exact URL equality. Printing a `WebSitePage` or `ExternalPage` without a trailing slash (`https://example.com` → `https://example.com/`) or any redirecting URL fails `url == source.url` and cancels printing.
- **Fix:** Check `Origin(url) == source.origin` for main-frame navigations, matching Windows `PrintWebView2` and Linux `PrintWebKitView` (per Decision #6).
- **Status:** ✅ Fixed. `PrintWebView` allows every navigation of the page or its frames within the source's origin (`Origin(url) == source.origin`), as `PrintWebView2` and `PrintWebKitView` do (per Decision #6). Not covered by a new test: it needs a page that redirects, or a web site; the printing tests still pass.

### 32. [Low] `windowWillEnterFullScreen` fails to reset a shaped window to rectangular before the transition
- **Location:** `Sources/SwiftDuet/Platforms/AppKit/NativeWindow.swift:699-704`
- **Root cause & impact:** Calls `updateShape()`, which checks `window.styleMask.contains(.fullScreen)`. During `windowWillEnterFullScreen`, `.fullScreen` is not yet in `styleMask`, so `updateShape()` re-applies the non-rectangular shape instead of `.rectangle`.
- **Fix:** Track an `isEnteringFullScreen` flag (or pass an explicit `isFullScreen: Bool` parameter to `updateShape()`), resetting it in `windowDidEnterFullScreen` / `windowDidFailToEnterFullScreen`.
- **Status:** ✅ Fixed. `NativeWindow` keeps `isEnteringFullScreen` from `windowWillEnterFullScreen(_:)` to `windowDidEnterFullScreen(_:)` or the new `windowDidFailToEnterFullScreen(_:)`, which gives the window its shape back, and `updateShape()` draws a rectangle meanwhile. Test: `aShapedWindowIsARectangleBeforeItGoesIntoFullScreen` (macOS `AppKitWindowShapeTests`).

### 33. [Low] `AppKitStatusItemIcon` PNG scale validation allows `.infinity`
- **Location:** `Sources/SwiftDuet/Platforms/AppKit/NativeStatusItem.swift:147-158`
- **Root cause & impact:** `guard scale > 0` passes for `Double.infinity`, yielding a `0 × 0` `NSImage` instead of firing `programmingError`.
- **Fix:** Change guard to `guard scale.isFinite, scale > 0`.
- **Status:** ✅ Fixed. The guard is `scale.isFinite, scale > 0`, and the message and `AppKitStatusItemIcon.scale`'s documentation say "a finite number greater than 0". Test: `anIconMacOSCantDrawIsAProgrammingError` (macOS `AppKitStatusItemTests`) adds an infinite scale.

---

## Linux (`Platforms/GTK` & `Platforms/WebKitGTK`)

### 34. [High] `PrintWebKitView.load` hangs forever on non-provisional load failure or failure after redirect
- **Location:** `Sources/SwiftDuet/Platforms/WebKitGTK/PrintWebKitView.swift:68-74`, `Sources/SwiftDuet/Platforms/WebKitGTK/WebKitView.swift:462-474`
- **Root cause & impact:** `WebKitView.loadFailed` sets `hasFailed = true` and sends `.failed(page: page, isProvisional: event == WEBKIT_LOAD_STARTED)` (also missing `WEBKIT_LOAD_REDIRECTED`, so `WebKitGTKWebView` fails to call `bridge?.navigationFailed()` after a redirect). `PrintWebKitView.receive` ignores `.failed` when `isProvisional == false`, and when WebKit subsequently emits `WEBKIT_LOAD_FINISHED`, `WebKitView.loadChanged` suppresses `.finished` because `hasFailed` is `true`. `PrintWebKitView.completion` is never called, permanently hanging `NativePrintDialog` and `DialogPresenter`.
- **Fix:** Treat both `WEBKIT_LOAD_STARTED` and `WEBKIT_LOAD_REDIRECTED` as provisional in `WebKitView.loadFailed`, and in `PrintWebKitView.receive`, call `end(loaded: false)` on `.failed` regardless of `isProvisional`.
- **Status:** ✅ Fixed. `WebKitView.loadFailed(_:error:)` counts a failure after `WEBKIT_LOAD_REDIRECTED` as provisional too, so `WebKitGTKWebView` restores the bridge after it, and `PrintWebKitView` ends with `loaded: false` on any failure. Not compiled or tested here (no Linux machine): left to CI and `PrintDialog` tests on Linux.

### 35. [High] `GTKWindow.destroy()` leaks `GSimpleActionGroup`, all `GSimpleAction`s, and their `SignalReceiver`s
- **Location:** `Sources/SwiftDuet/Platforms/GTK/GTKWindow.swift:489-494`
- **Root cause & impact:** `setMenuBar` creates `actions` (`g_simple_action_group_new()`) and unrefs the old group on replacement (line 513), but `destroy()` only calls `signals.disconnect(from: actions)` (which does not disconnect signals connected to individual `GSimpleAction` objects) and never calls `g_object_unref(UnsafeMutableRawPointer(actions))`, leaking the entire action group and all menu signal receivers on every closed window.
- **Fix:** Disconnect signals on each action (or disconnect all menu signals via a dedicated `SignalSet` / `signals.disconnectAll()`) and call `g_object_unref(UnsafeMutableRawPointer(actions))` and clear `self.actions = nil` in `destroy()`.
- **Status:** ✅ Fixed. `GTKWindow.destroy()` releases the window's own reference to the action group and forgets it; the group's actions then go with it, which disconnects their `activate` handlers and releases the `SignalReceiver` references they held, as replacing the menu bar already did. Not compiled or tested here (no Linux machine).

### 36. [Medium] `GetProperty` on `com.canonical.dbusmenu` leaks all non-requested floating `GVariant`s
- **Location:** `Sources/SwiftDuet/Platforms/GTK/GTKStatusItem.swift:655-665`
- **Root cause & impact:** `Self.properties(of: node)` allocates floating `GVariant*` values for every property of the node; `.first(where: { $0.0 == name })?.1` keeps at most one and discards the rest without sinking/unreffing them.
- **Fix:** Sink and unref all non-selected `GVariant*`s (or build only the requested property's `GVariant*`).
- **Status:** ✅ Fixed. `GetProperty` keeps the value asked for and sinks and frees every other floating `GVariant` that `properties(of:)` made. Not compiled or tested here (no Linux machine).

### 37. [Medium] First ordinary window misses the application menu bar if a `StatusItem` window is already attached
- **Location:** `Sources/SwiftDuet/Platforms/GTK/PlatformApplication.swift:123-127`
- **Root cause & impact:** `windowWillAttach` checks `!Desktop.shared.windows.contains(where: { $0 !== window && $0.isAttached })` without filtering `$0.statusItem == nil`, so attaching a `StatusItem` window first prevents the first ordinary window from receiving the application menu bar.
- **Fix:** Add `&& $0.statusItem == nil` to the predicate.
- **Status:** ✅ Fixed. `windowWillAttach(_:)` ignores status items' windows, both as the window being attached and among the windows already attached. Not compiled or tested here (no Linux machine).

### 38. [Medium] Disabled submenus remain enabled in GTK window menu bars
- **Location:** `Sources/SwiftDuet/Platforms/GTK/GTKWindow.swift:565-569`
- **Root cause & impact:** `Menu+GTK.swift:97` propagates `isEnabled` into `GTKMenuItem(.submenu)` (honored by `GTKStatusItem`), but `GTKWindow.menu(of:)` uses `g_menu_append_submenu` and ignores `item.isEnabled`.
- **Fix:** Reflect `item.isEnabled` for submenus in `GTKWindow.menu(of:)` (e.g., bind a disabled `GSimpleAction` on the submenu item or disable its child actions/item as supported by `GMenu`).
- **Status:** ✅ Fixed. `GTKWindow.menu(of:actions:shortcuts:)` adds a disabled submenu with the new `addDisabledSubmenu(_:_:to:actions:)`: its `GMenuItem` has an `action` attribute naming an action of its own that is never enabled, which GTK's menu tracker shows as insensitive; its items were already disabled by the resolver. Not compiled or tested here (no Linux machine); whether GTK greys out the submenu's own title wasn't seen.

### 39. [Medium] `SecretServiceStore.prompt(_:)` can deadlock permanently if Secret Service vanishes (and accepts spoofed signals)
- **Location:** `Sources/SwiftDuet/Platforms/GTK/SecretServiceStore.swift:256-274`
- **Root cause & impact:** Subscribes to `Completed` with `sender: nil` (allowing any session bus client to emit it) and loops `while !outcome.isCompleted` without monitoring service disconnect or name-owner loss. If `org.freedesktop.secrets` crashes or restarts during a prompt, `Secrets`'s serial queue deadlocks for the lifetime of the process.
- **Fix:** Pass the resolved unique bus name (or `"org.freedesktop.secrets"`) as `sender`, and subscribe to `NameOwnerChanged` / connection close so the loop exits with an error if the service disappears.
- **Status:** ✅ Fixed. `prompt(_:)` subscribes to `Completed` from `org.freedesktop.secrets` only, and to the bus's `NameOwnerChanged` for that name; a one-second timeout source in the call's own context wakes the wait so that it also sees a closed bus. If the service changes owner or the bus closes before the prompt completes, it throws `SecretsError.failed(_:)` instead of waiting forever. Not compiled or tested here (no Linux machine).

### 40. [Low] Repeated `GTKWindow.setContentSize` spawns stacked uncancelled timeout chains
- **Location:** `Sources/SwiftDuet/Platforms/GTK/GTKWindow.swift:357-360`
- **Root cause & impact:** Each `setContentSize` schedules another `g_timeout_add_once` polling loop without cancelling any pending source ID, prematurely exhausting `resizeAttempts < 20`.
- **Fix:** Store the active timeout source ID and call `g_source_remove` before scheduling a new one (and in `destroy()`).
- **Status:** ✅ Fixed. `applyRequestedSize()` schedules a check only if none is scheduled (`isResizeCheckScheduled`), so sizes asked for one after the other share one chain of checks, each attempt counting once; the check reads the latest requested size. A check left after `destroy()` finds no window, through its weak reference, as before. Not compiled or tested here (no Linux machine).

---

## Windows (`Platforms/Win32` & `Platforms/WebView2`)

### 41. [High] `PrintWebView2.load(completion:)` can hang forever without invoking `completion`
- **Location:** `Sources/SwiftDuet/Platforms/WebView2/PrintWebView2.swift:52-70`, `126-148`
- **Root cause & impact:**
  - `init?` does not return `nil` when `createLayerView` returns `nil`, and `load(completion:)` hits `guard let layerView else { return }` without calling `end(loaded: false)` (unlike `print` and `printToPDF`, which explicitly complete with `.failed`).
  - If `allowsNavigation` returns `false` on the initial load (`navigation == nil`), `navigation` remains `nil`, so `navigationCompleted` ignores the failed navigation and never calls `end(loaded: false)`.
- **Fix:** Return `nil` from `init?` if `createLayerView` returns `nil` (destroying `layerWindow`), call `end(loaded: false)` in `load(completion:)` if `layerView == nil`, and call `end(loaded: false)` when `!isAllowed && navigation == nil`.
- **Status:** ✅ Fixed. `init?(source:owner:)` destroys its window and fails when `createLayerView` gives no webview; `load(completion:)` ends with `false` at once without a webview; and a navigation that isn't allowed before the document's own started ends the load with `false`. Not compiled or tested here (no Windows machine).

### 42. [Medium] First ordinary window misses the application menu bar if a `StatusItem` window is already attached
- **Location:** `Sources/SwiftDuet/Platforms/Win32/PlatformApplication.swift:113-117`
- **Root cause & impact:** Same bug as Linux #37: checks `$0 !== window && $0.isAttached` without `$0.statusItem == nil`.
- **Fix:** Add `&& $0.statusItem == nil` to the predicate.
- **Status:** ✅ Fixed. As on Linux (#37): `windowWillAttach(_:)` ignores status items' windows, both as the window being attached and among the windows already attached. Not compiled or tested here (no Windows machine).

### 43. [Medium] Stale `.resourceRequested` events after `load(newPage)` are answered with the new page's content
- **Location:** `Sources/SwiftDuet/Platforms/WebView2/LayerWebView.swift:220-227`, `Sources/SwiftDuet/Platforms/WebView2/WebView2.swift:243-250`
- **Root cause & impact:** `receiveWebViewEvent` routes `.resourceRequested` without checking `page == owner.page`, so in-flight requests from an outgoing page are answered with the new page's `source?.content` (unlike `WebKitGTKWebView`). Additionally, in `WebView2.load`, if `PageSource(...)` returns `nil`, `page` is not incremented, allowing late events from the previous page to pass `page == owner.page`.
- **Fix:** Gate `.resourceRequested` on `page == owner.page` (abandoning stale requests), and always increment `page` in `WebView2.load` before returning when `PageSource` is `nil`.
- **Status:** ✅ Fixed. `receiveWebViewEvent` passes on `.resourceRequested` only for the page loaded last, like the other events of a page; a stale request is released unanswered, which abandons it. `WebView2.load(_:)` counts a new page even when `PageSource` gives none, so the events of the page before stop counting. Not compiled or tested here (no Windows machine).

### 44. [Medium] Non-recoverable browser process crash leaves unsent `@Ask` continuations hanging
- **Location:** `Sources/SwiftDuet/Platforms/WebView2/WebView2.swift:336-345`
- **Root cause & impact:** When `isPageLost == true` and `code != renderProcessExited` (browser process exited, leaving the window permanently blank), line 343 only calls `owner?.bridge?.navigationStarted()` instead of closing the bridge (`owner?.bridge = nil`), leaving unsent and future `@Ask(timeout: nil)` calls suspended forever.
- **Fix:** Close the bridge (`owner?.bridge = nil`) on non-recoverable process loss.
- **Status:** ✅ Fixed. When the page is lost with the browser's process, `processFailed(_:isPageLost:)` closes the window's bridge (`owner?.bridge = nil`) instead of only telling it that a navigation started. Not compiled or tested here (no Windows machine).

### 45. [Medium] `scaleFactor == .nan` bypasses clamping and is passed to WebView2
- **Location:** `Sources/SwiftDuet/Platforms/Win32/NativePrintDialog.swift:54-59`
- **Root cause & impact:** In Swift, `min(max(.nan, 0.1), 2)` evaluates to `.nan`. In release builds (where `programmingError` does not trap), `NaN` is passed directly to `ICoreWebView2PrintSettings_put_ScaleFactor`.
- **Fix:** Check `settings.scaleFactor.isFinite` and fall back to `1.0` when non-finite before clamping.
- **Status:** ✅ Fixed. A NaN scale factor, still a programming error, becomes 1, the default, before the value reaches WebView2; `Win32PrintConfiguration.scaleFactor`'s documentation says so. Infinities were already clamped. Not compiled or tested here (no Windows machine).

### 46. [Low] `send(_:toFirstInstanceNamed:timeout:)` truncates sub-second `Duration`s to `0` ms
- **Location:** `Sources/SwiftDuet/Platforms/Win32/ApplicationInstances.swift:51`
- **Root cause & impact:** `UInt32(clamping: timeout.components.seconds * 1000)` drops `attoseconds`, turning e.g. `.milliseconds(500)` into `0` ms.
- **Fix:** Include `timeout.components.attoseconds / 1_000_000_000_000_000` (with safe overflow clamping).
- **Status:** ✅ Fixed. The new `ApplicationInstances.milliseconds(of:)` counts the attoseconds too, rounded up so that a positive timeout never becomes 0, without overflow, from 0 to `UInt32.max`. Test: `timeoutsAreWholeMillisecondsRoundedUp` (`WindowsTests`, not run here; the same function, run on macOS, gave the expected values).

### 47. [Low] `defaultExtension` reads `fileTypes.first` instead of the first non-empty `FileType`
- **Location:** `Sources/SwiftDuet/Platforms/Win32/NativeFileDialog.swift:70`
- **Root cause & impact:** Unlike `fileTypes(of:)` at line 85 (which filters `!$0.extensions.isEmpty`), line 70 reads `settings.fileTypes.first?.extensions.first`, returning `nil` if the first `FileType` has an empty extensions list.
- **Fix:** Use `settings.fileTypes.first { !$0.extensions.isEmpty }?.extensions.first`.
- **Status:** ✅ Fixed. The default extension is the first of the first file type with extensions, the first type that the dialog lists. Not compiled or tested here (no Windows machine).
