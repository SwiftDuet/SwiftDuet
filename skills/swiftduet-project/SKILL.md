---
name: swiftduet-project
description: Configure SwiftDuet project layout, Package.swift manifests, SwiftDuet/app traits (ApplePrivateAPIs, WithAppleSwiftLog, WindowsUndocumentedAPIs, HotReloadable), frontend delivery modes (LocalPage, bundled/linked CassettePage, Vite FrontendSource), SDBundlerMailbox, helper Scripts/*.py, sd-cli (generate, cassette, bundle), and Distribute.yaml packaging profiles; update SwiftDuet to a newer release (release notes, migration guides, installed skills). Use when scaffolding or restructuring a SwiftDuet app, editing Package.swift or Distribute.yaml, wiring cassettes/plugins/traits, setting up dev/release scripts, or updating or upgrading SwiftDuet.
---

# SwiftDuet Project, Build System & Packaging

## 1. Toolchain & CLI Invariants
- `swift-tools-version: 6.4`. SwiftDuet supports `.macOS(.v12)`+ (sample apps target `.macOS(.v14)`).
- Every Swift target in app/tests MUST enable: `swiftSettings: [.enableUpcomingFeature("ApproachableConcurrency")]`.
- **CLI invocation:** ALWAYS run `swift run sd-cli ...` (or `swift package --allow-writing-to-package-directory sd-cli ...`) from the package root. NEVER depend on a global `sd-cli` on `PATH` (guarantees version match with resolved SwiftDuet).
- **No cross-compilation:** `sd-cli bundle` builds only the host OS format (`MacOSAppBundle` on macOS, `WindowsExeFolder` on Windows, `LinuxElfFolder` on Linux). Architectures can cross: `WindowsExeFolder.Architectures: [x86_64, arm64]` builds both on either PC.
- **Linux build prereqs:** `pkg-config libgtk-4-dev libwebkitgtk-6.0-dev` (GTK 4.14+, WebKitGTK 2.40+).
- **Dynamic libraries:** SwiftPM links same-package `.dynamic` products statically. Any library that must ship as `.dylib`/`.dll`/`.so` MUST live in a separate local package (e.g., `.package(path: "MyModel")`).

## 2. SwiftDuet Package Products & Traits
Dependency in `Package.swift`:
```swift
.package(url: "https://github.com/SwiftDuet/SwiftDuet.git", from: "1.8.0")
// With optional traits:
.package(url: "https://github.com/SwiftDuet/SwiftDuet.git", from: "1.8.0", traits: [.defaults, "ApplePrivateAPIs"])
```

| Product | Kind | Purpose |
|---|---|---|
| `SwiftDuet` | lib | Core runtime + `@Exposed`/`@Tell`/`@Invocable`/`@Ask` macros |
| `Cassette` | lib | `Cassette`, `CassettePage`, C registry (optional; `SwiftDuet` does not depend on it) |
| `CassettePacking` | lib | `Cassette.pack(_:to:)` writer/LZ4HC compressor (separate so reader-only apps omit compressor) |
| `LoopbackRedirect` | lib | `LoopbackRedirectListener` (`127.0.0.1` HTTP server for OAuth PKCE; independent of `SwiftDuet`) |
| `SwiftDuetBundler` | lib | `sd-cli bundle` as a library, for tools that read, check or edit `Distribute.yaml` (`Schema`, `ProfileDocument.check(…)`). Apps don't need it to be bundled. Adds `Yams.txt`, `LibYAML.txt` + `PathWorks.txt` to bundled licences. |
| `SwiftDuetTesting` | lib | Headless `TestPage` (`#if DEBUG` only; compiles empty with warning in release) |
| `sd-cli` | exec | Subcommands: `generate`, `cassette`, `bundle`, `bundle mailbox`, `--version` |
| `SwiftDuetGenPlugin` | buildTool | Emits JS only into target resource bundle root on every build |
| `SwiftDuetCommand` | command | Verb `sd-cli` (`generate`, `cassette`, `bundle`); needs `--allow-writing-to-package-directory` |
| `SwiftDuetTestPagePlugin` | buildTool | Emits `<Module>TestPages.swift` (`--emit swift`) into test targets using `SwiftDuetTesting` |

| Trait | Defined In | Default | Effect / Constraint |
|---|---|---|---|
| `ApplePrivateAPIs` | `SwiftDuet` | off | Compiles macOS KVC `drawsBackground` (transparent/HUD `WKWebView`) & `_relatedWebView` (`WebProcessGroup`). **Hard error** under `Distribution: AppStore`. |
| `WithAppleSwiftLog` | `SwiftDuet` | off | Routes `SDLogger` `.console` sink to `swift-log` on Windows/Linux (Apple always uses `os.Logger`). Adds `SwiftLog.txt` + `SwiftLogNotice.txt` to bundled licences. |
| `WindowsUndocumentedAPIs` | `SwiftDuet` | **on** | Compiles the undocumented Windows calls that make menus (menu bar, pop-up, tray) follow dark mode. Off: menus stay light. Lost if `traits:` omits `.defaults`. |
| `HotReloadable` | App package | off | Convention: `#if HotReloadable` switches `Window.page` to `ExternalPage(http://localhost:5173/)`. Run with `swift run --traits HotReloadable --scratch-path .build/HotRun <App>` to isolate build cache from `.build`. |

**SwiftPM trait rule:** `swift build --traits X` disables default traits unless `defaults` is named (`--traits defaults,X`). In `Distribute.yaml`, `Traits: [X]` auto-includes defaults while `DefaultTraits: true` (default); `Traits: all` + `DefaultTraits: false` is an error.

## 3. Model Project Layout & Frontend Placement
PascalCase directories and files; no abbreviations in directory names.

```text
Package.swift              Distribute.yaml (opt)        .swift-version / .swiftformat (opt)
.gitignore                 # .build, .bundlerBuild, .swiftpm, Package.resolved, /Info.plist, .DS_Store
Artwork/Icon/Icon.png      # 1024x1024 master PNG (+ Artwork/.gitignore)
Documentation/             # (+ Documentation/.gitignore)
Distributables/            # gitignored outputs (+ Distributables/.gitignore)
FrontendSource/            # Vite/TS/React/Svelte project if compiled (+ FrontendSource/.gitignore)
Sources/<AppName>/         # Executable Swift sources
Sources/SDBundlerMailbox/  # Committed AppIdentity.swift written by sd-cli bundle
Tests/<AppName>Tests/      # Swift Testing suite
Scripts/                   # Python 3 automation (invokes `swift run sd-cli`)
```

### Frontend & Cassette Placement Matrix (Invariant)
| Delivery Mode | Unpacked Web Assets | Cassette Location | Manifest Wiring | Gitignored Outputs |
|---|---|---|---|---|
| Loose bundle (`LocalPage`) | `Sources/<AppName>/Frontend/` | — | App target `resources: [.copy("Frontend")]` (or `.process("Web")` ONLY with `SwiftDuetGenPlugin`) | `Sources/<AppName>/Frontend/.gitignore` if Vite builds here |
| Bundle cassette (`CassettePage(file)`) | `Sources/Frontend/` | `Sources/<AppName>/Frontend/Main.cassette` | App depends on `Cassette`; `resources: [.copy("Frontend")]` | `Sources/Frontend/.gitignore` (if Vite) + `Sources/<AppName>/Frontend/.gitignore` |
| Linked cassette (`CassettePage(embedded:)`) | `Sources/Frontend/` | `Sources/FrontendCassette/` (`Main.cassette` + `Main.cassette.c` + `include/`) | C target `FrontendCassette` depends on `Cassette`; App depends on `Cassette` + `"FrontendCassette"` | `Sources/Frontend/.gitignore` (if Vite) + `Sources/FrontendCassette/.gitignore` (`*.cassette`, `*.cassette.c`) |

Constraints:
- SwiftPM bundles resources ONLY inside a Swift target's source dir and NEVER generates resource bundles for C targets.
- Unpacked cassette source pages MUST sit outside `Sources/<AppName>/` (or be `exclude:`d if inside a C target) so SwiftPM does not bundle raw files or compile `.c`/`.h` inside them.
- Vite `build.outDir` writes directly to the "Unpacked Web Assets" path above.

## 4. `sd-cli` Command Reference

All subcommands accept `--color <auto|always|never>`, `-q`/`--quiet` (suppresses progress lines), and `--json` (machine-readable JSON on stdout; NDJSON for `generate -w`). Human lines start with `sd-cli:` (clang-style severities and source snippets on errors); `cassette list` without `--json` stays raw for piping.

### Generator (`generate`)
```bash
swift run sd-cli generate <inputs...> [-e ts|js|swift] [-r <emit-root>] [-o <out-dir>] [--module <name>] [--testable] [-w]
swift package --allow-writing-to-package-directory sd-cli generate [--target <name>]... [-e ts|js] [-r <dir>] [-w]
```
- Unchanged files are not rewritten (preserves watcher mtimes). Never deletes obsolete files.
- `SwiftDuetGenPlugin` (buildTool): JS only, outputs flat into bundle root by filename only; requires `.process("<Dir>")` so HTML sits at bundle root beside `./Window.js`, and requires single-line plain string literals in `@Exposed("...")`.
- `SwiftDuetTestPagePlugin` (buildTool): scans test target + local package deps (with `--testable`), emits `<Module>TestPages.swift`.

### Cassettes (`cassette`)
```bash
swift run sd-cli cassette pack <dir> [-o <x.cassette>] [--c-source] [--name <name>] [--mime <ext>=<type>]... [-f]
swift run sd-cli cassette list <x.cassette> [-l]
swift run sd-cli cassette unpack <x.cassette> [-o <dir>] [-f]
swift package --allow-writing-to-package-directory sd-cli cassette [pack] [--target <name>]...
```
- `--c-source` emits `<Name>.cassette.c` (never `<Name>.c`) using C23 `#embed` + `__attribute__((constructor, used))` registering via `swiftduet_cassette_register_v1`.
- Incremental packing skips rewrite when paths/sizes/MIME/CRC-32 match; dotfiles skipped; already-compressed media and files >16 MiB stored uncompressed; shared ≤64 KiB LZ4HC(12) dictionary.
- First plugin run before any `.c` file exists MUST pass `--target <CTargetName>` (SwiftPM ignores empty C targets). SwiftPM 6.4 build-tool plugins cannot generate compiled C files → pack via script/command plugin before `swift build`.

### Bundler (`bundle`)
```bash
swift run sd-cli bundle [Package.swift] [Distribute.yaml...] -p <profile> -o <dir> [-f] [-c] [--apple-compliance-check true|false]
swift run sd-cli bundle mailbox [Package.swift] [Distribute.yaml...] -p <profile>   # writes AppIdentity.swift only; any OS profile
```
- Builds in `.bundlerBuild` (isolated from `.build`; copies `.build` dependency checkouts to avoid network refetch). `-c` removes `.bundlerBuild` on success.
- **Mailbox convention:** Target named `SDBundlerMailbox` (fallback: `SDBundleMailbox`, `SDMailbox`) receives `AppIdentity.swift` (`appID`, `name`, `version`, `numericVersion`, `buildNumber`, `copyright`, `urlSchemes`, `documentTypes`, `profile`). Commit it so everyday `swift build` compiles.

## 5. `Distribute.yaml` Core Schema
Dictionary of profiles. Keys are `PascalCase`. Inheritance MUST be quoted: `"Mac: Base, Release":`. Dicts deep-merge; scalars/lists replace wholesale. Multiple YAML files overlay in CLI order.

- **Virtual profile:** no format key (reusable parent; cannot be passed to `-p`).
- **Concrete profile:** exactly one format key: `MacOSAppBundle`, `WindowsExeFolder`, or `LinuxElfFolder`.
- **String macros** (expanded after inheritance, before validation, in values/list items only—never keys): `#GitTag` (strips leading `v`), `#GitCommit` (12-char hash), `($ENV_VAR)` (errors if unset; `$VAR`/`${VAR}`/`$(VAR)` are NOT expanded). Quote strings starting with `#` or containing ` #`.

| Scope | Key | Default / Values |
|---|---|---|
| Top-level | `AppID`*, `Name`*, `Version`* (`X.Y.Z...`), `BuildNumber`, `Product`, `Icon` (1024² PNG), `Copyright`, `URLSchemes` | `*` required. `Product` required if >1 executable. |
| `DocumentTypes` (root only; list) | `Name`*, `Extensions`* (no dots), `Declaration`* (`Exported` own format\|`Imported` another app's\|`System` already known), `UTI` (* on macOS), `MIMEType` (* on Linux), `ConformsTo` (`[public.data, public.content]`), `Role` (`Editor`\|`Viewer`), `Icon` (1024² PNG with the page drawn), `MacOSIcon` (`{ Background: png, Image: png, Text: … }`\|`.icns`\|`auto`), `WindowsIcon` (`.ico`), `FreeDesktopIcon` (`.svg`\|`{ SVGIcon, PNGIcons }`) | File associations; files reach `open(urls:)`. macOS: `Info.plist`. Linux: `.desktop` + `mime/packages/<AppID>.xml` (effective once installed). Windows: registered in `run()` from `Desktop.shared.documentTypes` (in an MSIX: its manifest). A platform's icon key replaces `Icon` there; layers not with `System`. |
| Build | `Configuration` (`release`\|`debug`), `Traits`, `DefaultTraits` (`true`), `Optimization` (`none`\|`speed`\|`size`\|`unchecked`), `DeadStrip`, `CrossModuleOptimization`, `LTO` (`none`\|`thin`\|`full`), `Defines`, `DebugSymbols` (`embedded`\|`separate`\|`none`), `ScrubBuildPaths`, `Sanitizers` (`address`\|`thread`\|`undefined`), `SwiftFlags`, `CFlags`, `CxxFlags`, `LinkerFlags`, `SwiftBuildFlags` | In `release`: `DeadStrip`, `ScrubBuildPaths`, `LinuxBuilding.AsNeeded`, `LinuxBuilding.Hardening`, `WindowsBuilding.Hardening` default `true`. `*Flags` auto-wrap `-Xswiftc`/`-Xcc`/`-Xcxx`/`-Xlinker`. |
| Platform Build | `MacOSBuilding`, `LinuxBuilding` (`Linker`: `default`\|`lld`\|`mold`\|`gold`, `AsNeeded`, `Hardening`), `WindowsBuilding` (`ICF`, `Hardening`, `StackSize`) | Format-independent; place in shared `Base`. |
| Licences | `Licenses`: `true`\|`false` or `{ SwiftDuetLicenses: true, Copy: [...] }` | Auto-copies `SwiftDuet.txt` + conditional `WebView2.txt`, `LZ4.txt`, `SwiftLog*.txt`, `Wrappe.txt`. |
| `MacOSAppBundle` | `Architectures` (`[arm64, x86_64]`), `MinimumSystemVersion`, `Category`, `ExecutableName`, `AppIcon` (`.icon`), `Icns`, `ApplicationIsAgent` (no Dock icon; also needs `Desktop.shared.showsDockIcon = false`), `ApplicationProhibitsMultipleInstances`, `DefaultLocalization` (`en`), `Localizations`, `SupportsAutomaticTermination`, `SupportsSuddenTermination`, `AppTransportSecuritySettings` (`AllowsLocalNetworking`, `ExceptionDomains`, `AllowArbitraryLoadsInWebContent`, `AllowsArbitraryLoadsForMedia`, `AllowArbitraryLoads`), `InfoPlist` (any other key), `Distribution`, `Capabilities`, `PrivacyManifest`, `Signature`, `Notarization`, `DiskImage`, `InstallerPackage`, `ZipArchive` | For signing, notarization, App Store, capabilities, privacy manifests, DMG/PKG, read [references/distribution-compliance.md](./references/distribution-compliance.md). |
| `WindowsExeFolder` | `Architectures` (host's; `[x86_64, arm64]` → `<out>/x86_64` + `<out>/arm64`, or `Name-x86_64.zip` + `Name-arm64.zip`), `Packaging` (`copy`\|`system`\|`static`\|`wrappe`), `WrappeCompressionLevel` (`22`), `AddVisualC++Runtime` (`false`), `Console` (`false`), `DPIAwareness` (`PerMonitorV2`), `Ico`, `CompanyName`, `FileDescription`, `Signature`, `MSIX`, `ZipArchive` (`FileName`, `Level`: `Optimal`\|`Fastest`\|`NoCompression`, `RootDirectory`) | `ZipArchive` requires PowerShell 7 (`pwsh`). The non-host architecture can't use `wrappe`. For Authenticode / Artifact Signing and MSIX / Microsoft Store, read [references/distribution-compliance.md](./references/distribution-compliance.md). |
| `LinuxElfFolder` | `Packaging` (`copy`\|`system`\|`static`\|`wrappe`), `WrappeCompressionLevel` (`22`), `Categories`, `DesktopEntry`, `FreeDesktopIcon` (`.svg`\|`{ SVGIcon: svg, PNGIcons: {16: path, ...} }`), `TapeArchive` (`FileName`, `RootDirectory`, `Compress: { Compressor: xz\|gz, Level: 0..9 }`), `Flatpak` (`FileName`, `Permissions: [Network, StatusItems, Audio]`, `FinishArguments`, `MetaInfo`, `RuntimeVersion`, `Branch`) | Adds `$ORIGIN` rpath; writes `<AppID>.desktop` + hicolor icons. `SVGIcon`/`PNGIcons` directly in `LinuxElfFolder` are deprecated: put them in `FreeDesktopIcon`. For Flatpaks, read [references/distribution-compliance.md](./references/distribution-compliance.md). |

## 6. Standard Helper Scripts (`Scripts/`)
- **Always:** `Run.py` (prep frontend/bindings/cassette → `swift run`), `Gen.py` (`sd-cli generate`), `HotGen.py` (`sd-cli generate -w`).
- **Conditional:** `BuildFrontend.py` / `HotRunFrontend.py` (Vite), `HotRun.py` (Vite + `swift run --traits HotReloadable --scratch-path .build/HotRun`), `Distribute.py` (prep → `sd-cli bundle`), `Format.py` (`swiftformat`).

## 7. Updating SwiftDuet
- Latest release: https://github.com/SwiftDuet/SwiftDuet/releases. Raise `from:` in `Package.swift`, run `swift package update`.
- SemVer. The release notes of every version skipped list what's new (adopt it to pay down tech debt) and, for major versions, a migration guide.
- Installed SwiftDuet skills: replace them with `skills/` from the resolved checkout (`.build/checkouts/SwiftDuet/skills/`) so they match the version in use. Checkout files are read-only: copy contents only (e.g. `dd`), leaving no read-only files in the skills directory.
