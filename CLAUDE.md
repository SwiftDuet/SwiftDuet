# SwiftDuet

SwiftDuet (officially abbreviated SD) is a Swift framework for multi-platform desktop applications (macOS, Windows and Linux) whose interface is a web page shown in the system's webview, with an object-oriented API: each window is a subclass of `Window`.

Key documentation to read and keep in step with the code:

- `Documentation/ArchitectureSummary.md`: short overview of the architecture; start here for quick orientation.
- `Documentation/ArchitectureDesign.md`: the philosophy, pieces, internals and reference appendix. Read before changing the design and update whenever the architecture changes.
- `Documentation/Decisions.md`: discarded alternatives and open questions. Add a row when a design decision is taken.
- `Documentation/GeneratorManual.md`: user manual of `sd-cli generate` and its plugins (options, rules, messages).
- `Documentation/Cassette.md`: cassette overview, binary format, `sd-cli cassette`, `Cassette` and `CassettePacking`.
- `Documentation/BundlerManual.md`, `Documentation/BundlerManual-AppleCompliance.md`, `Documentation/BundlerManual-MicrosoftCompliance.md` and `Documentation/BundlerManual-Flatpak.md`: user manual of `sd-cli bundle`, its command plugin, profile keys, formats, options, messages, macOS Apple compliance (`Distribution`, `Capabilities`, `PrivacyManifest`, `Signature`, `Notarization`, `DiskImage`, `InstallerPackage` and the compliance check) and Windows Microsoft compliance (`WindowsExeFolder`'s `Signature` and `MSIX`) and Flatpaks (`LinuxElfFolder`'s `Flatpak`).
- `Documentation/SampleApps.md`: the sample apps (in separate repositories) and what each demonstrates.
- Model project layout: `Documentation/ModelProjectOrganization.md` in https://github.com/SwiftDuet/CreateAppAssistant.

## Commands

```bash
swift build
swift test
swift test --skip DesktopTests                               # as CI does: without tests that need a graphical session
swift test --traits default,ApplePrivateAPIs                 # with the code the App Store doesn't allow
swift test --disable-default-traits                          # on Windows, without the undocumented APIs
sudo apt install pkg-config libgtk-4-dev libwebkitgtk-6.0-dev  # on Linux, before the first build
swiftformat Package.swift Sources Tests Plugins              # uses the project's .swiftformat
swiftformat --lint Package.swift Sources Tests Plugins
swift run Lab                                                 # manual test app for trying features by hand
Scripts/SetVersion.sh [X.Y.Z[-prerelease]]                   # sets SwiftDuet's version (prints it without an argument)
git config core.hooksPath Scripts/Hooks                      # once per clone: enable pre-commit hook
Scripts/Documentation.sh [port]                              # builds the DocC site (as Documentation.yml does), serves and opens it
```

- **Pre-commit hook (`Scripts/Hooks/pre-commit`, Python):** refuses a commit if any target would compile two Swift files of the same name on any platform, reading each platform's exclusions from `Package.swift`. Can be run by hand without committing.
- **Versioning (`Scripts/SetVersion.sh`):** SwiftDuet and `sd-cli --version` share `Sources/SwiftDuetVersion`, which only `Scripts/SetVersion.sh` edits. A release is the commit that sets it, tagged without a `v` (e.g. `1.0.0`). For non-prerelease versions the script also updates `from:` in `README.md`, `Documentation/GeneratorManual.md`, `WindowConfiguration.transparent(_:)`'s doc comment, `skills/swiftduet-project/SKILL.md`, the skills plugin's `version` in `.claude-plugin/marketplace.json`, and (if `../Learn` is present) the site's `swiftDuetVersion` and its examples' `Package.swift` (committed separately in `Learn`). Sample apps' `Package.swift` files are raised by hand. Teach the script whenever another document shows how to depend on SwiftDuet.
- **`sd-cli` and `SwiftDuetCommand`:** one executable (`swift run sd-cli --version`) with subcommands `generate`, `cassette` and `bundle`, mirrored by the `SwiftDuetCommand` plugin:

```bash
# Generator (typed TS/JS bindings for @Exposed windows; or Swift TestPage extensions with -e swift)
swift run sd-cli generate <Swift files or directories> [-e ts|js] [-r <emit root>] [-o <directory>] [-w]
swift run sd-cli generate <Swift files or directories> -e swift --module <name> [--testable] [-o <directory>] [-w]
swift package --allow-writing-to-package-directory sd-cli generate [--target <name>] [-w]

# Cassettes (embedded page archives; plugin packs C targets depending on Cassette — pass --target before first C files exist)
swift run sd-cli cassette pack <directory> [-o <x.cassette>] [--c-source] [--name <name>] [--mime <ext>=<type>] [--force]
swift run sd-cli cassette list <x.cassette> [--long]
swift run sd-cli cassette unpack <x.cassette> [-o <directory>] [--force]
swift package --allow-writing-to-package-directory sd-cli cassette [pack] [--target <name>]

# Bundler (builds in .bundlerBuild beside .build; defaults to Package.swift and Distribute.yaml)
swift run --package-path <SwiftDuet> sd-cli bundle [Package.swift] [Distribute.yaml...] [-p <profile>] -o <directory> [-f] [-c] [--apple-compliance-check true|false]
swift package --allow-writing-to-package-directory sd-cli bundle [-p <profile>] -o <directory> [-f] [-c]
swift run --package-path <SwiftDuet> sd-cli bundle mailbox [Package.swift] [Distribute.yaml...] [-p <profile>]  # only writes AppIdentity.swift into SDBundlerMailbox (or SDBundleMailbox, SDMailbox)
```

- **Sample apps** (`Clicker`, `DuetPaint`, `CassetteApp`, `UUIDBar`, `SampleOAuthLogin`) live in separate repositories and depend on released `1.0.0+` versions of SwiftDuet. To test local changes against one, run `swift package edit SwiftDuet --path <this checkout>` in its directory, then `swift package unedit SwiftDuet` afterwards.

## Layout

- `Sources/SwiftDuet/Application`: public API for application lifecycle (`Desktop`, `DesktopDelegate`), windows (`Window`, `WindowConfiguration`, `WindowShape`, `ShapePath`, `WebProcessGroup`), dialogs (`FileDialog`, `PrintDialog`, `ShareSheet`, `ModalDialog`), menus (`MenuBar`, `Menu`, `MenuItem`, `KeyboardShortcut`), hotkeys (`Hotkey`), status items (`StatusItem`, `StatusItemIcon`), `UserSettings`, `Secrets`, `UserNotifications`, `Clipboard`, `StandardTexts`, `Page`, and geometry (`Size`, `Point`, `Rect`, `EdgeInsets`).
- `Sources/SwiftDuet/Bridge`: message protocol, exposure tables, `@Ask` questions, and `BeScript.swift` (generated from `Sources/BeScript`). Under `#if DEBUG` only, also includes `TestingConnection.swift` (connects an unattached window to `SwiftDuetTesting`'s `TestPage` and exposes bridge JSON rules) and `Bridge` question-expiry helpers.
- `Sources/BeScript`: `be.js` (documented with JSDoc; not a SwiftPM target) and `Sync.py` (Python), which minifies `be.js` with a pinned `esbuild` via `bunx` (Bun must be on `PATH`), preserving top-level and property names, and writes `Sources/SwiftDuet/Bridge/BeScript.swift`. Never edit `BeScript.swift`; change `be.js` and run `Sources/BeScript/Sync.py` (`--check` fails if out of sync).
- `Sources/SwiftDuet/Serving`: origins, `LocalPage`, `LiteralPage`, `ExternalPage`, `WebSitePage`, `be://` file server rules, `Range` header, and navigation policy.
- `Sources/SwiftDuet/JSON`, `Support`: JSON settings and `programmingError()`.
- `Sources/SwiftDuet/Logging`: `SDLogger` (including `SDLogger.swiftDuet`) and `SDLoggerSink`s: `.console` (Apple's system log on Apple platforms; `swift-log` with the optional `WithAppleSwiftLog` trait, or `LogPrinter.standardOutput` on a dedicated serial queue elsewhere), `.file(_:)` (`LogPrinter+File.swift`, one shared printer per standardised file path), and `.array(_:)` (`SDLoggerLogArray`, synchronous in-memory capture for tests).
- `Sources/SwiftDuet/Platforms`: the three platform "worlds", each excluded by `Package.swift` on the other platforms:
  - macOS: `AppKit` and `AppleWK`
  - Windows: `Win32` and `WebView2`
  - Linux: `GTK` and `WebKitGTK`
  Each port provides internal `PlatformApplication`, `NativeWindow`, `NativeModalDialog`, `NativeFileDialog`, `NativePrintDialog`, `NativeShareSheet` (never available on Linux), `NativeStatusItem`, `NativeClipboard`, settings/secrets stores (`KeychainStore`, `CredentialStore`, `SecretServiceStore`, and `PortalSecretStore` in a Flatpak), the global hotkeys (`CarbonHotkeys`, `HotkeyRegistration`, `PortalHotkeys`), and `platform…` properties for `WindowConfiguration` and standard menu items. The only public platform-specific API in the ports is `Window`'s `addOverlay(_:)` and `removeOverlays(where:)` (`Window+AppKitSpecific.swift`, `Window+Win32Specific.swift` with `Win32Overlay`, `Window+GTKSpecific.swift` with `GTKOverlay`), and on Linux `Desktop.Linux.disableTransparentHugePages()` (`Desktop+GTKSpecific.swift`), called inside `#if os(...)`.
- `Sources/WindowsLayer`: Windows-only C layer on its own thread (windows, menu bars, hotkeys, webviews, overlays, status items, dialogs, the share window, clipboard, registry settings, Credential Manager secrets; undocumented APIs only with the `WindowsUndocumentedAPIs` trait, as in `DarkMenu.c`). `WebView2` contains Microsoft's unchanged `WebView2.h` and matching static loader libraries. Used directly by `Platforms/Win32` and `Platforms/WebView2`.
- `Sources/CGTK`: Linux-only system library target for GTK 4 and WebKitGTK via `pkg-config` (not a product). GTK runs on `GTKThread`, which owns `GTKWindow` and `WebKitView`.
- `Sources/SwiftDuetMacros` and `Sources/SwiftDuetSyntax`: `@Exposed`, `@Tell`, `@Invocable` and `@Ask` macros (`swift-syntax`), and the shared declaration-parsing rules used by both the macros and the generator so they never disagree.
- `Sources/MIMETypes`: file-extension MIME types shared by `SwiftDuet` and `CassetteWriting`.
- `Sources/WindowsIdentity`: identifiers by which Windows knows an application (the COM class of its notifications' clicks), shared by `SwiftDuet` and `SwiftDuetBundler`, whose MSIX manifest must give the same.
- Cassette targets (optional; `SwiftDuet` doesn't depend on any of them):
  - `Sources/Cassette`: `Cassette` and `CassettePage` (reader).
  - `Sources/CassettePacking`: `Cassette.pack(_:to:)` (writer), kept separate so reader-only apps don't link the compressor — `Cassette` and `CassetteFormat` must not depend on `CassettePacking` or `CassetteWriting`.
  - `Sources/CassetteFormat` and `Sources/CassetteWriting`: cassette format reader and writer/compressor/C-source generator, shared with `sd-cli cassette`.
  - `Sources/CassetteRegistry`: C registry for cassettes embedded via `#embed`.
  - Uses unchanged LZ4 1.11.1 from SwiftDuet's fork (https://github.com/SwiftDuet/lz4, branch `release`), which adds `Package.swift` for the `LZ4` module (`lz4.c`, `lz4hc.c`).
- `Sources/LoopbackRedirect`: optional `LoopbackRedirect` module (`LoopbackRedirectListener`), a minimal HTTP server on `127.0.0.1` over BSD sockets and Winsock (`Socket`) for browser OAuth redirects. Independent of `SwiftDuet`.
- `Sources/SwiftDuetGenerator`: generates typed TypeScript or JavaScript (JSDoc) for `@Exposed("path")` windows; run by `sd-cli generate`. With `--emit swift` (`TestPageEmitter.swift`), emits constrained `TestPage` extensions for every `@Exposed` window in a module.
- `Sources/SwiftDuetBundler`: the bundler behind `sd-cli bundle`, and an optional library product for tools that read, check or edit `Distribute.yaml` (`Schema`, `ProfileDocument.check(_:configurationDirectory:git:environment:)`). It doesn't depend on `SwiftDuet`:
  - `Configuration`: YAML profiles (Yams), inheritance, schema, macros (git's and `($VAR)`), `AppVersion`, `BuildOptions`, `ProfileReport` (the check without building, which `Bundler` shares), `MacOSCapabilities`, `MacOSDistribution`, `WindowsArchitecture`, `WindowsMSIXOptions`, `LinuxFlatpakOptions`.
  - `Package`: `PackageGraph` (from `swift package describe`, `dump-package`, `show-dependencies`), `Licences`, `PrivacyManifest`, and the `SDBundlerMailbox` convention (`Mailbox`).
  - `Tools`: system-tool wrappers (`Toolbox`, `Subprocess`, `Git`, `FileSystem`, `Paths`, `PropertyList`, `SHA256`, `WindowsSystem`, `MergeModule`, `XML`).
  - `Formats`: `DistributableFormat` (`MacOSAppBundle`, `WindowsExeFolder`, `LinuxElfFolder`), `MacOSCompliance`, `MacOSContainers` (DMG/PKG), `WindowsMSIX` (MSIX/MSIXBundle), `LinuxFlatpak` (Flatpak manifest and single file), `ProvisioningProfile`, `Wrappe`, and `Archive`.
- `Sources/SwiftDuetVersion`: `swiftDuetVersion`, printed by `sd-cli --version`.
- `Sources/SwiftDuetCLI` and `Sources/SwiftDuetCLIMain`: `sd-cli` library and executable (`SwiftDuetCLI.swift`, `GenerateCommand.swift`, `CassetteCommand.swift`, `BundleCommand.swift`, `ParentProcess.swift`, and `ConsoleStyle.swift`, which prefixes every line with bold `sd-cli:`, colours clang-style severities and source diagnostics, styles messages in `#5CCABF` teal in a terminal, and provides `--color`, `--quiet` and `--json`).
- `Plugins/SwiftDuetGenPlugin`: build-tool plugin running `sd-cli generate` to emit JavaScript into the target's resource bundle on every build.
- `Plugins/SwiftDuetTestPagePlugin`: build-tool plugin for test targets using `SwiftDuetTesting`; runs `sd-cli generate --emit swift` over the test target and its local package dependencies (passing `--testable` for dependencies).
- `Sources/SwiftDuetTesting`: optional `SwiftDuetTesting` library product for headless window tests, compiled only under `#if DEBUG` (empty with a compiler warning in release builds). Provides `TestPage` (a simulated page communicating over the real bridge for an unattached window, with typed members generated by `SwiftDuetTestPagePlugin`), `TestQuestion`, `BeError` and `TestPageError`. Imports `Testing` and installs `ProgrammingErrors.reporter` when a `TestPage` is created so programming errors record test issues instead of trapping.
- `Plugins/SwiftDuetCommand`: command plugin (`swift package --allow-writing-to-package-directory sd-cli <generate|cassette|bundle>`) dispatching to `Generate.swift`, `Cassette.swift` and `Bundle.swift`, with `ParentProcess.swift`.
- `Sources/LabVideo`: Windows-only C target implementing the lab's Media Foundation video player.
- `Sources/Lab`: manual test application (executable target, not a product) demonstrating dialogs, printing, the share sheet (`ShareWindow`), standard texts, `Desktop.openExternally(_:)` with `LoopbackRedirect`, `Desktop.shared.secrets` (`org.swiftduet.Lab`), `Desktop.shared.notifications` with the delegate's `didRespond(to:)` (`NotificationsWindow`, which needs a bundle on macOS), frameless resizing, shaped windows, native overlays (calendar and video player on all three platforms), `Window.webViewOpacity` set from another window's slider, Windows's materials behind the page with and without a frame (`BackdropsWindow`), files and images dropped on a page's drop zones (`acceptsFileDrops`), a status item whose click opens an ordinary window (`DocumentStatusItem`), and `Desktop.shared.appearance` beside the page's `prefers-color-scheme`, with a log of the delegate's and the window's `didChangeAppearance(to:)` (`AppearanceWindow`), and a window's hotkeys beside the application's global ones, with a second window to see which responds (`HotkeysWindow`), and full screen, with and without a frame (`FullScreenWindow`). Plain HTML/JS pages live in `Web/` beside plugin-generated JS.
- `Sources/LabStatusItem`: application with only a status item (executable target, not a product), whose popover isn't kept loaded (`keepsWindowLoaded` is `false`) and shows how long it took to open, from the click to the page loaded, to see how much memory the application takes with and without the popover's web process.
- `Licenses`: per-platform (`macOS`, `Windows`, `Linux`) licence texts applications must distribute with SwiftDuet.
- `PrivacyManifests`: `.xcprivacy` manifests for modules calling Apple's required-reason APIs (`SwiftDuet`, `LoopbackRedirect`), merged by `sd-cli bundle` into macOS bundles, with `README.md` documenting each reason.
- `skills`: installable agent skills for developers building applications with SwiftDuet (`swiftduet-project`, `swiftduet-authoring`, `swiftduet-troubleshoot`, with Tier-2 references under each skill's `references/` directory). Validated by `Scripts/CheckSkills.py`.
- `.claude-plugin/marketplace.json`: makes the repository a Claude Code plugin marketplace (`swiftduet`) offering the skills as one plugin (`swiftduet`, source `./`), installed with `/plugin marketplace add SwiftDuet/SwiftDuet` and `/plugin install swiftduet@swiftduet`. The plugin lists each skill, so a new skill must be added there (`Scripts/CheckSkills.py` checks it); its `version` is SwiftDuet's, so users get the skills' changes with each release. `claude plugin validate .` checks the format. [skills.sh](https://skills.sh) (`npx skills add SwiftDuet/SwiftDuet`) finds the same skills, but also searches `.claude/skills` and `.agents/skills`, so a skill there for working on SwiftDuet itself, such as `swiftduet-release`, takes `metadata: internal: true` in its frontmatter to stay out of it.

Only `Sources/SwiftDuet/Platforms` may import AppKit, WebKit, `WindowsLayer` or `CGTK`; the rest of `SwiftDuet` is platform-neutral (non-UI targets such as `sd-cli`, `SwiftDuetCommand`, `SwiftDuetGenerator`, `SwiftDuetBundler` and `LoopbackRedirect` may import `WinSDK` for OS, process, filesystem or socket calls). `WindowsLayer` doesn't know SwiftDuet. `CassetteFormat`, `CassetteWriting` and `sd-cli` don't depend on `SwiftDuet`; `sd-cli bundle` uses only system tools and carries none.

## Conventions

- Swift 6.4, macOS 12, GTK 4.14 and WebKitGTK 2.40 on Linux, `ApproachableConcurrency` upcoming feature. `Window` and `Desktop` are `@MainActor`.
- Documentation and code comments are in British English.
- Every public declaration has Apple-quality documentation: one-sentence summary, discussion, `- Parameters:`, `- Returns:`, and examples where they help. Keep each public module's `.docc` catalogue updated when adding or renaming public symbols. Every internal or private function has at least one `///` line.
- SwiftDuet's messages go to `SDLogger.swiftDuet`, never `print`.
- Programming errors go through `programmingError()`: a fatal error in debug builds, a log entry in release builds, after which the code carries on in the documented way. Tests verify release behaviour with `ProgrammingErrors.$recorder`. In debug builds, `ProgrammingErrors.reporter` (installed by `SwiftDuetTesting`) intercepts programming errors and records them as test issues instead of trapping.
- **Linux threading:** use GTK and WebKitGTK only on GTK's thread via `GTKThread.post` and `GTKThread.sync` (closures are `@Sendable` so they aren't isolated to the main actor), and never wait for the main actor there. Send events back as main-actor tasks via `EventRelay`. Signal handlers must be file-level functions.
- **Flatpak:** its sandbox (`Sandbox.isFlatpak`) hides the session bus's services: whatever the Linux port asks of one must have a way through the desktop's portal there (`DesktopPortal`, `PortalNotifications`, `PortalSecretStore`), or a permission in `LinuxFlatpakOptions.Permission`.
- **Windows threading:** never wait for the main thread on the windows' thread. A closure passed to C inside a `@MainActor` method is isolated to the main actor and stops the process when called from another thread: always use a file-level function.
- **Apple private APIs:** compile only under `#if ApplePrivateAPIs` (trait is off by default so apps can ship to the App Store). Without it, log a warning in debug builds and do nothing in release builds.
- **Windows undocumented APIs:** use documented functions wherever they can do the job. What needs others compiles only under `#if WindowsUndocumentedAPIs`, in Swift and in C (trait is on by default). Check the version of Windows before calling a function by its number, carry on if it's missing, and leave the system's behaviour as it is without the trait.
- JSON uses Foundation's `JSONEncoder` and `JSONDecoder`; don't add a custom encoder.
- **Tests (swift-testing):**
  - Headless tests: `SwiftDuetTests` (all platforms), platform targets (`MacTests`, `WindowsTests`, `LinuxTests`), and module targets (`CassetteTests`, `LoopbackRedirectTests`, `SwiftDuetBundlerTests`, `SwiftDuetCLITests`, `SwiftDuetGeneratorTests`, `SwiftDuetMacrosTests`, `SwiftDuetTestingTests`). `SwiftDuetTestingTests` exercises `SwiftDuetTestPagePlugin` with both local windows and windows from `TestPageWindows` (`Tests/TestPageWindows`, a non-product helper target imported with `@testable import`).
  - Graphical-session tests and every test using `Desktop.shared` go in `DesktopTests` (platform-specific files in `macOS/`, `Windows/`, `Linux/`). `ScreenTests` serialises cross-platform, Windows and Linux suites.
  - Real webview harnesses: `WebViewTests` (hidden `WKWebView` on macOS), `WebView2Tests` (Windows, needs a screen) and `WebKitGTKTests` (Linux, needs a display).
  - CI (`.github/workflows/CI.yml`) builds and tests macOS, Windows and Linux on pushes and PRs to `main`, skipping `DesktopTests`, and builds nothing when every new commit is `docs:` or `style:`. Every run, including those, checks `skills` with `Scripts/CheckSkills.py`.

## Working on this project

- Investigate by reading the code; don't create throwaway probe apps. Exception: checking how an SDK behaves (such as Foundation on Windows) with a small throwaway program outside the repository, deleted afterwards.
- Keep `Licenses` up to date whenever runtime dependencies or bundled code (not build tools) are added, removed or updated, or `LICENSE` changes; update affected platform directories and `Licenses/README.md`. Keep copies identical to their sources:
  - `Licenses/Windows/WebView2.txt` ← `Sources/WindowsLayer/WebView2/LICENSE.txt`
  - `Licenses/{macOS,Windows,Linux}/LZ4.txt` ← LZ4 fork's `lib/LICENSE`
  - `Licenses/{macOS,Windows,Linux}/Yams.txt` and `PathWorks.txt` ← their `LICENSE`; `LibYAML.txt` ← `License` of https://github.com/yaml/libyaml, whose code Yams carries without it
  - `Licenses/{Windows,Linux}/SwiftLog.txt` and `SwiftLogNotice.txt` ← swift-log's `LICENSE.txt` and `NOTICE.txt`
  - `Licenses/{Windows,Linux}/Wrappe.txt` ← wrappe and the crates its runner (`startpe`) links on that platform (`cargo tree -e normal --target x86_64-pc-windows-msvc` or `x86_64-unknown-linux-gnu` on its `Cargo.toml`, excluding procedural macros); re-check when `sd-cli bundle` moves to another version of wrappe.
- Keep `PrivacyManifests` up to date whenever macOS runtime code (not `sd-cli`, macros or generator) starts or stops calling an Apple required-reason API (`UserDefaults`, `ProcessInfo.systemUptime`, `stat`, file modification dates, etc.): update the module's `.xcprivacy` and `PrivacyManifests/README.md`, and register any new module in `PrivacyManifest.swiftDuetModules` (`Sources/SwiftDuetBundler/Package/PrivacyManifest.swift`).
- Raise `LinuxFlatpakOptions.defaultRuntimeVersion`, and the version in `Documentation/BundlerManual-Flatpak.md` and the skills, when GNOME releases a new runtime (every six months; each is supported for about a year), after running a Flatpak with it.
- Keep `skills` up to date whenever public SwiftDuet APIs, macros, bridge rules, `Package.swift` products or traits, `sd-cli` commands/options, `Distribute.yaml` keys, model project layout, or cross-platform behaviours and pitfalls change; run `Scripts/CheckSkills.py` to verify frontmatter, links, products, traits, and version consistency.
- Don't add sections to documents that weren't asked for.
- Commit messages follow [Conventional Commits 1.0.0](https://www.conventionalcommits.org/en/v1.0.0/): `type(scope): summary`, with `type` one of `feat`, `fix`, `docs`, `refactor`, `perf`, `test`, `build`, `ci`, `style`, `chore` or `revert`, and the summary in the imperative, starting in lower case and without a full stop. Optional `scope`: `sd-cli`, `generate`, `cassette`, `bundle`, `bridge`, `macos`, `windows` or `linux`. Breaking public API changes take `!` before the colon and a `BREAKING CHANGE:` footer stating what applications must change. Releases (`Scripts/SetVersion.sh`) use `chore(release): X.Y.Z`. Don't rewrite earlier commits that predate this.
- Don't open the Windows VM yourself. Connecting with `ssh vm-win` doesn't open it, so building and testing there over SSH is fine while it's open; if it isn't, say so and leave it to the user.
- Commit and push only when asked.
