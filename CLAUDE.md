# SwiftDuet

SwiftDuet (officially abbreviated SD) is a Swift framework for desktop applications whose interface is a web page shown in the system's webview, with an object-oriented API: each window is a subclass of `Window`. macOS is implemented; Windows and Linux are in progress.

Read these before changing the design:

- `Documentation/ArchitectureDesign.md`: the philosophy, the pieces and how they work, with a reference appendix. Keep it in step with the code whenever the architecture changes.
- `Documentation/Decisions.md`: alternatives discarded and open questions. Add a row when a design decision is taken.

`Documentation/GeneratorManual.md` is the user manual of `sd-cli generate` and its plugins. Keep it in step with the generator's options, rules and messages.

`Documentation/Cassette.md` introduces cassettes and specifies their file format. Keep it in step with the format, `sd-cli cassette` and the `Cassette` and `CassettePacking` modules.

`Documentation/BundlerManual.md` is the user manual of `sd-cli bundle` and its command plugin, and `Documentation/BundlerManual-AppleCompliance.md` its annex about Apple's requirements on macOS: `Distribution`, `Capabilities`, `PrivacyManifest`, `Signature`, `Notarization`, `DiskImage`, `InstallerPackage` and the compliance check. Keep them in step with the profiles' keys, the formats, the options and the messages.

The layout that a project made with SwiftDuet follows, and that the sample apps follow, is `Documentation/ModelProjectOrganization.md` in CreateAppAssistant's repository, https://github.com/SwiftDuet/CreateAppAssistant, whose wizard makes projects with it.

`Documentation/SampleApps.md` lists the sample apps, each in a repository of its own, and what each shows. Keep it in step with them.

## Commands

```bash
swift build
swift test
swift test --skip DesktopTests                           # as CI does: without the tests that need a graphical session
swift test --traits default,ApplePrivateAPIs               # with the code the App Store doesn't allow
sudo apt install pkg-config libgtk-4-dev libwebkitgtk-6.0-dev   # on Linux, before the first build
swiftformat Package.swift Sources Tests Plugins          # the project's .swiftformat
swiftformat --lint Package.swift Sources Tests Plugins
swift run SwiftDuetLab                                   # the lab, an application in which to try the features by hand
Scripts/SetVersion.sh [X.Y.Z[-prerelease]]               # sets SwiftDuet's version, here and in the docs and Learn/; without an argument, prints it
git config core.hooksPath Scripts/Hooks                  # once per clone: the hooks in Scripts/Hooks, before commits
Scripts/Documentation.sh [port]                          # makes the DocC site, as .github/workflows/Documentation.yml does, serves it on localhost and opens it
```

`Scripts/Hooks/pre-commit`, in Python, refuses a commit in which a target would compile two Swift files of the same name on any platform, which Swift doesn't allow, reading what each platform leaves out from `Package.swift`; run it by hand to check without committing.

SwiftDuet's version is that of its tool, `sd-cli`, too, which prints it with `--version`. It lives in `Sources/SwiftDuetVersion`, which only `Scripts/SetVersion.sh` changes; a release is the commit that sets it, tagged with the version without a `v` (`0.0.1`). For a release (not a prerelease) the script also sets the `from:` of the dependency in `README.md`, `Documentation/GeneratorManual.md` and the documentation of `WindowConfiguration.transparent(_:)`, and, if `../Learn` is there, the site's `swiftDuetVersion` and the `from:` in its examples' `Package.swift`, which are then committed in Learn's repository; the samples' `Package.swift` are raised by hand. When another document comes to say how to depend on SwiftDuet, teach the script.

SwiftDuet's tool is one executable, `sd-cli`, with the subcommands `generate`, `cassette` and `bundle`; its command plugin, `SwiftDuetCommand`, takes the same subcommands. `swift run sd-cli --version` prints the version.

The generator, from the command line or as the package's command plugin:

```bash
swift run sd-cli generate <Swift files or directories> [-e ts|js] [-r <emit root>] [-w]
swift package --allow-writing-to-package-directory sd-cli generate [--target <name>] [-w]
```

Cassettes, the archives of pages that an application embeds in its executable, with `sd-cli cassette` or its command plugin, which packs each directory of the package's cassette targets (C targets that depend on the `Cassette` product; name a target with `--target` before it has C files):

```bash
swift run sd-cli cassette pack <directory> [-o <x.cassette>] [--c-source] [--mime <ext>=<type>] [--force]
swift run sd-cli cassette list <x.cassette> [--long]
swift run sd-cli cassette unpack <x.cassette> [-o <directory>] [--force]
swift package --allow-writing-to-package-directory sd-cli cassette [pack] [--target <name>]
```

The bundler, which builds a package's product and makes a distributable of it, as a profile of the package's `Distribute.yaml` says (an application bundle on macOS, a folder on Windows and Linux). From the package's directory, with the defaults `Package.swift` and `Distribute.yaml`, or with its command plugin; it builds in `.bundlerBuild`, beside `.build`:

```bash
swift run --package-path <SwiftDuet> sd-cli bundle [Package.swift] [Distribute.yaml] -p <profile> -o <directory> [-f]
swift package --allow-writing-to-package-directory sd-cli bundle -p <profile> -o <directory> [-f]
```

The sample apps, Clicker, DuetPaint, CassetteApp, UUIDBar and SampleOAuthLogin, are in repositories of their own, listed in `Documentation/SampleApps.md`, and not in this one. They depend on SwiftDuet by its URL, from a release, 1.0.0 or later, up to the next major version, so a change here reaches them once it's released; to try one before, run `swift package edit SwiftDuet --path <this checkout>` in its directory, and `swift package unedit SwiftDuet` afterwards.

## Layout

- `Sources/SwiftDuet/Application`: `Desktop`, `DesktopDelegate`, `Window`, `WindowConfiguration`, `WebProcessGroup`, `FileDialog`, `PrintDialog`, `ModalDialog`, `UserSettings`, `Secrets`, `Clipboard`, `MenuBar`, `Menu`, `MenuItem`, `KeyboardShortcut`, `StandardTexts`, `StatusItem`, `StatusItemIcon`, `Page`, `WindowShape`, `ShapePath`, `Size`, `Point`, `Rect`, `EdgeInsets`.
- `Sources/SwiftDuet/Bridge`: the message protocol, the exposure tables, questions, and `be.js` (`BeScript.swift`, made from `Sources/BeScript`).
- `Sources/BeScript`: `be.js`, the source of the `BeScript` enum, which isn't a target, and `Sync.py`, in Python, which writes `Sources/SwiftDuet/Bridge/BeScript.swift` from it, minified by a pinned esbuild through `bunx` (Bun must be on the `PATH`), which keeps the top-level and property names. Change `be.js`, documented with JSDoc, never `BeScript.swift`, and run `Sources/BeScript/Sync.py` (`--check` fails if the two differ).
- `Sources/SwiftDuet/Serving`: origins, `LocalPage`, `LiteralPage`, `ExternalPage` and `WebSitePage` and the `be://` file server's rules, the `Range` header, the navigation policy.
- `Sources/SwiftDuet/JSON`, `Support`: JSON settings and `programmingError()`.
- `Sources/SwiftDuet/Logging`: `SDLogger`, the logger for applications and SwiftDuet itself (`SDLogger.swiftDuet`), routing to `SDLoggerSink`s: `.console` by default (Apple's system log on Apple platforms; `swift-log` with the optional `WithAppleSwiftLog` trait, or `LogPrinter.standardOutput` on a dedicated serial queue elsewhere), `.file(_:)` (`LogPrinter+File.swift`, one shared printer per standardized file path), and `.array(_:)` (`SDLoggerLogArray`, synchronous in-memory capture for tests).
- `Sources/SwiftDuet/Platforms`: the platform "worlds". `AppKit` and `AppleWK` are macOS's; `Win32` and `WebView2` are Windows's, and `GTK` and `WebKitGTK` Linux's, both in progress. Each port has directories of its own there, left out by `Package.swift` on the other platforms, and provides its own `PlatformApplication`, `NativeWindow`, `NativeFileDialog`, `NativePrintDialog`, `NativeStatusItem`, `NativeClipboard`, the stores of the user's settings and of the secrets (`KeychainStore`, `CredentialStore`, `SecretServiceStore`), and the `platform…` properties through which the core reads a `WindowConfiguration` and the standard menu items. What a port declares is internal, except its extension of `Window` with `addOverlay(_:)` and `removeOverlays(where:)`, which show the platform's own views above the page and which applications call within the platform's `#if`. Every platform has the same two methods: macOS, in `AppKit/Window+AppKitSpecific.swift`, with AppKit's views in the page's container (`PageContainerView`); Windows, in `Win32/Window+Win32Specific.swift`, with `Win32Overlay`, whose host window the application fills on the windows' thread; and Linux, in `GTK/Window+GTKSpecific.swift`, with `GTKOverlay`, whose host widget, an `OpaquePointer`, the application fills on GTK's thread through a system library target of GTK of its own, since `CGTK` isn't a product.
- `Sources/WindowsLayer`: in C, what SwiftDuet needs from Windows, on a thread of its own: windows and their menu bars, webviews, the overlays in front of them, status items, dialogs and the clipboard, the registry's values for the user's settings, and the Credential Manager's credentials for the secrets. Only documented functions. `WebView2` has Microsoft's `WebView2.h`, unchanged, and its loader's static libraries, of the same version. It exists only on Windows, and `Platforms/Win32` and `Platforms/WebView2` use it directly: the native objects hold the layer's, and its handlers are functions of their files.
- `Sources/CGTK`: the system library target of GTK 4 and WebKitGTK, through `pkg-config`, which exists only on Linux. GTK runs on a thread of its own, `GTKThread`, where the objects that use it live (`GTKWindow`, `WebKitView`).
- `Sources/SwiftDuetMacros`: the `@Exposed`, `@Tell`, `@Invocable` and `@Ask` macros (swift-syntax).
- `Sources/SwiftDuetSyntax`: the rules for reading those declarations, shared by the macros and the generator, so they never disagree.
- `Sources/MIMETypes`: the MIME types of file name extensions, shared by `SwiftDuet` and `CassetteWriting`.
- `Sources/Cassette`: the optional `Cassette` module, `Cassette` and `CassettePage`. `Sources/CassettePacking`: the optional `CassettePacking` module, `Cassette.pack(_:to:)`, apart so that an application that only reads cassettes doesn't carry the compressor: `Cassette` and `CassetteFormat` must not depend on it or on `CassetteWriting`. `Sources/CassetteFormat`: the cassette format, read, and `Sources/CassetteWriting`, written, with the compressor and the C files, both shared with `sd-cli cassette`. `Sources/CassetteRegistry`: in C, the registry of the cassettes that the generated C files embed with `#embed`. Cassettes are compressed with LZ4's library, 1.11.1, unchanged, from SwiftDuet's fork, https://github.com/SwiftDuet/lz4 (branch `release`), which adds a `Package.swift` with the `LZ4` module (`lz4.c` and `lz4hc.c`). `SwiftDuet` doesn't depend on any of them.
- `Sources/LoopbackRedirect`: the optional `LoopbackRedirect` module, `LoopbackRedirectListener`, a minimal HTTP server on 127.0.0.1 that receives the redirect with which a login in the browser returns, over BSD sockets and Winsock (`Socket`). It doesn't depend on `SwiftDuet`, which doesn't depend on it.
- `Sources/SwiftDuetGenerator`: the generator, which writes typed TypeScript or JavaScript (JSDoc) for each `@Exposed("path")` window, run by `sd-cli generate`.
- `Licenses`: for each platform (`macOS`, `Windows`, `Linux`), the licence texts that an application built with SwiftDuet must include with its own: SwiftDuet's and those of the third-party code that ends up in the application.
- `PrivacyManifests`: the privacy manifests (`.xcprivacy`) of the modules that call Apple's required-reason APIs, `SwiftDuet` and `LoopbackRedirect`, which `sd-cli bundle` merges into a macOS bundle's `PrivacyInfo.xcprivacy`, with a `README.md` that says where and why each API is called.
- `Sources/SwiftDuetBundler`: the bundler, run by `sd-cli bundle`. `Configuration`: the YAML file, read with Yams, its profiles, their inheritance and the schema of their keys, git's macros, replaced in every string of a profile, and the version; `Package`: the package, from `swift package describe`, `dump-package` and `show-dependencies`, with the resource bundles and licences a product needs, and the `SDBundlerMailbox` convention (`Mailbox`); `Tools`: the system's tools it runs; `Formats`: the distributables, `MacOSAppBundle`, `WindowsExeFolder` and `LinuxElfFolder`, through the `DistributableFormat` protocol, and the archives that can replace them (`Archive`).
- `Sources/SwiftDuetVersion`: SwiftDuet's version, `swiftDuetVersion`, which `sd-cli` prints with `--version`.
- `Sources/SwiftDuetCLI`: `sd-cli`, the executable: `SwiftDuetCLI.swift`, the root command, which prints the version, and `GenerateCommand.swift`, `CassetteCommand.swift` and `BundleCommand.swift`, the subcommands, over `SwiftDuetGenerator`, `CassetteFormat`, `CassetteWriting` and `SwiftDuetBundler`, with `ParentProcess.swift`, by which `generate --watch` stops when the process that started it ends.
- `Plugins/SwiftDuetGenPlugin`: the build-tool plugin, which runs `sd-cli generate` to put JavaScript into the target's resource bundle on every build.
- `Plugins/SwiftDuetCommand`: the command plugin, `swift package --allow-writing-to-package-directory sd-cli <generate|cassette|bundle>`, whose `SwiftDuetCommand.swift` dispatches on the first argument to `Generate.swift` (which writes each file where its `@Exposed` path says), `Cassette.swift` and `Bundle.swift`, with `ParentProcess.swift`.
- `Sources/LabVideo`: in C, the lab's video player on Windows, a control made with Media Foundation. It exists only on Windows.
- `Sources/SwiftDuetLab`: the lab, an application in which to try SwiftDuet's features by hand, whose first window has a button for each of the others. Three of them list what happened in them: the dialogs, modal dialogs made in its page, the standard texts, in English or in Portuguese, file dialogs and printing, in one; in another, `Desktop.openExternally(_:)` and the `LoopbackRedirect` module, whose listener it can send the browser to with a query of its own; and, in a third, `Desktop.shared.secrets`, under the lab's identifier, `org.swiftduet.SwiftDuetLab`. The fourth has no frame, and shows its size as the user resizes it by its edges and corners. The fifth has no frame either, and a shape that its page chooses: rounded corners, circular or continuous, a superellipse drawn as a path for each size, or a ticket made from a PNG image stretched in nine parts. The sixth shows the system's calendar, an `NSDatePicker`, a month calendar or a `GtkCalendar`, above its page, over an empty element that the page keeps in its middle and measures, which it follows as the window is resized; it also plays a video that the user chooses, in an `AVPlayerView` on macOS, a player of its own on Windows and a `GtkVideo` on Linux, which uses `CGTK`, as an application would its own target of GTK. Its pages are plain HTML and JavaScript in `Web`, at the root of its resource bundle, beside the JavaScript that the build-tool plugin generates. It's an executable target without a product, so the packages that depend on SwiftDuet don't see it.

Only the directories in `Platforms` may import AppKit, WebKit, `WindowsLayer` or `CGTK`; the rest is platform-neutral. `WindowsLayer` doesn't know SwiftDuet. `CassetteFormat` and `CassetteWriting` don't depend on `SwiftDuet`, and neither does `sd-cli`, whose `bundle` uses only the system's tools and never carries one. `sd-cli` and its command plugin use WinSDK, for what needs the disk or other processes.

## Conventions

- Swift 6.4, macOS 12, GTK 4.14 and WebKitGTK 2.40 on Linux, the `ApproachableConcurrency` upcoming feature. Windows and `Desktop` are `@MainActor`.
- Documentation and code comments are in British English.
- Every public declaration has documentation of Apple's quality: a one-sentence summary, a discussion, `- Parameters:`, `- Returns:` and examples where they help. Every internal or private function has at least one `///` line.
- SwiftDuet's messages go to `SDLogger.swiftDuet`, never to `print`.
- Programming errors go through `programmingError()`: a fatal error in debug builds, a log entry in release builds, after which the code carries on in the documented way. Tests check the release behaviour with `ProgrammingErrors.$recorder`.
- On Linux, use GTK and WebKitGTK only on GTK's thread, through `GTKThread.post` and `GTKThread.sync`, whose closures are `@Sendable` so that they aren't isolated to the main actor, and never wait for the main actor there; send events back as main-actor tasks (`EventRelay`). Signal handlers are functions of their files.
- On Windows, use only documented functions, and never wait for the main thread on the windows' thread. A closure passed to C inside a `@MainActor` method is isolated to the main actor, and stops the process when another thread calls it: use a function of the file.
- Code that uses Apple's private APIs is compiled only with the `ApplePrivateAPIs` trait (`#if ApplePrivateAPIs`), which is off by default so that applications can go to the App Store. Without it, log a warning in debug builds and do nothing in release builds.
- JSON uses the system's `JSONEncoder` and `JSONDecoder`; don't add a custom encoder.
- Tests use swift-testing. Those that need no graphical session are in `SwiftDuetTests`, those of every platform, and in `MacTests`, `WindowsTests` and `LinuxTests`, those of one, each target only on its platform. Those that need one, and every test that uses `Desktop.shared`, are in `DesktopTests`, those of one platform in its directory (`macOS`, `Windows`, `Linux`); `ScreenTests` runs those of every platform, and those of Windows and Linux, one at a time. On macOS, `WebViewTests` drives a real, hidden WKWebView, so bridge and page behaviour can be tested without opening windows; on Windows, `WebView2Tests` does the same with WebView2, in a session with a screen, and on Linux, `WebKitGTKTests` with WebKitGTK, in a session with a display. CI, `.github/workflows/CI.yml`, builds the package and its tests on macOS, Windows and Linux, on each push to `main` and each pull request to it, and runs every test but those of `DesktopTests`; it builds nothing when every new commit is a `docs:` or a `style:` one.

## Working on this project

- Investigate by reading the code; don't create throwaway probe apps. The exception is checking how an SDK behaves, such as Foundation's on Windows: a small throwaway program is fine, outside the repository and deleted afterwards.
- Keep `Licenses` up to date. When a dependency or bundled code is added, removed or updated, or the `LICENSE` changes, check which platforms it reaches the application on and change their directories and `Licenses/README.md`. Only what is distributed with the application counts, not the build tools. The licence files are copies, kept identical to their source: `Licenses/Windows/WebView2.txt` is `Sources/WindowsLayer/WebView2/LICENSE.txt`, `Licenses/macOS/LZ4.txt` and `Licenses/Windows/LZ4.txt` are the fork's `lib/LICENSE`, and `SwiftLog.txt` and `SwiftLogNotice.txt`, in `Licenses/Windows` and `Licenses/Linux`, are swift-log's `LICENSE.txt` and `NOTICE.txt`. `Wrappe.txt`, in `Licenses/Windows` and `Licenses/Linux`, puts together the licence files of wrappe and of the crates that its runner, `startpe`, links on that platform (`cargo tree -e normal --target x86_64-pc-windows-msvc` or `x86_64-unknown-linux-gnu` on its `Cargo.toml`, without the procedural macros), each as its crate has it; check it when `sd-cli bundle` moves to another version of wrappe.
- Keep `PrivacyManifests` up to date. When code that reaches applications on macOS (not `sd-cli`, the macros or the generator) starts or stops calling one of Apple's required-reason APIs, such as `UserDefaults`, `ProcessInfo.systemUptime`, `stat` or a file's modification date, change its module's manifest and the table of `PrivacyManifests/README.md`; a new module with a manifest needs an entry in `PrivacyManifest.swiftDuetModules`, with the products that link it.
- Don't add sections to the documents that weren't asked for.
- Commit messages follow [Conventional Commits 1.0.0](https://www.conventionalcommits.org/en/v1.0.0/): `type(scope): summary`, with `type` one of `feat`, `fix`, `docs`, `refactor`, `perf`, `test`, `build`, `ci`, `style`, `chore` or `revert`, and the summary in the imperative, starting in lower case and without a full stop. The scope, when it helps, is the part changed: the tool (`sd-cli`) or one of its subcommands (`generate`, `cassette`, `bundle`), `bridge`, or a platform (`macos`, `windows`, `linux`). A breaking change of the public API takes `!` before the colon and a `BREAKING CHANGE:` footer saying what applications must change. A release, the commit of `Scripts/SetVersion.sh`, is `chore(release): X.Y.Z`. Earlier commits predate this; don't rewrite them.
- Don't open the Windows VM yourself. Connecting to it with `ssh vm-win` doesn't open it, so building and testing there over SSH is fine while it's open; if it isn't, say so and leave it to the user.
- Commit and push only when asked.
