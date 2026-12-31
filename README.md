# SwiftDuet

**SwiftDuet** is an open-source framework for building native, graphical, multi-platform applications (Windows, macOS and Linux) in Swift. The interface is written in HTML, CSS and JavaScript, and drawn by the operating system's own web engine.

- **Why Swift?** Swift is a mature, expressive language for writing safe, efficient applications of any complexity. Expressiveness matters more than ever: even when tools help write the code, someone still has to read, test and understand it.
- **Why a web frontend?** Modern OS web engines handle rich documents, complex controls, assistive technologies and custom branding with a strong balance of versatility and resource efficiency—and many engineers and designers already know them well.

### How it works

SwiftDuet is an object-oriented, main-actor-isolated runtime that pairs each native window (the sole owner of its state) with a document in an out-of-process web engine. They communicate over a strictly typed, asynchronous JSON message-passing bridge whose dispatch tables are synthesized by macros at compile time using just three primitives:

| Primitive | Direction | Role |
|---|---|---|
| `@Tell` | Swift → page | One-way state replication to the page |
| `@Invocable` | page → Swift | Remote procedure call from the page to Swift |
| `@Ask` | Swift ↔ page | Time-bounded query from Swift to the page |

## What does SwiftDuet do for me?

SwiftDuet shows native windows with a web page inside. Both the window and the engine that draws the page are native to the platform you build for:

| Platform | Window | Web engine |
|---|---|---|
| macOS | AppKit | WebKit |
| Windows | Win32 | WebView2 (based on Chromium) |
| Linux | GTK 4 | WebKitGTK |

Write your page with whatever you like—React, Svelte, Angular, three.js or plain HTML. If the web engine can draw it, SwiftDuet can show it.

SwiftDuet also provides the essentials that most graphical applications need:

- **File dialogs** to open and save files
- **System tray icon** (in the menu bar on macOS)
- **Encrypted storage** for sensitive data such as user tokens
- **Native integration** for menus, printing, the clipboard and user settings

### Command-line tools (`sd-cli`)

To help you develop and ship your application, SwiftDuet includes the `sd-cli` tool:

- **`sd-cli generate`** — Writes the JavaScript or TypeScript bindings that let a page talk to its window, so your editor catches mistakes as you type. See the [sd-cli generate documentation](https://swiftduet.github.io/CLI-Tools/generate/).
- **`sd-cli cassette`** — Packs an entire frontend into a single [**cassette**](#what-are-cassettes) file, which can live on disk or be embedded in your executable or dynamic library.
- **`sd-cli bundle`** — Turns your project into a distributable package (an application bundle on macOS, or a folder or single executable on Windows and Linux, optionally packed into a zip or tar, an MSIX package on Windows, or a Flatpak on Linux). Run it on each platform you want to support. See the [sd-cli bundle documentation](https://swiftduet.github.io/CLI-Tools/bundle/).

## What SwiftDuet isn't

- **A lowest common denominator.** Making an application easy to write once and run anywhere shouldn't hide platform strengths. When a platform offers a capability with no equivalent on the others, SwiftDuet still offers it and documents what to expect on each platform.
- **Bloatware.** The core `SwiftDuet` framework stays focused on what is essential to build an application. Extra capabilities live in separate libraries or frameworks.

## I want to use SwiftDuet in my Swift package

### Start a new project

The easiest way to begin is [Create App Assistant](https://github.com/SwiftDuet/CreateAppAssistant), a project-setup app made with SwiftDuet itself. [Download it](https://github.com/SwiftDuet/CreateAppAssistant/releases/latest) for macOS, Windows or Linux, or browse the [sample apps](Documentation/SampleApps.md) to see what you can build.

### Requirements

To add SwiftDuet to a package of your own, you need **Swift 6.4 or later**. Your application will run on:

- **macOS** 12 or later
- **Windows** 10 or 11 with the WebView2 Runtime (already included in Windows 11)
- **Linux** with GTK 4.14 and WebKitGTK 2.40 or later (to build on Ubuntu 24.04, first run `sudo apt install pkg-config libgtk-4-dev libwebkitgtk-6.0-dev`)

### Add the dependency

Add these lines to your `Package.swift`:

```swift
// In your package dependencies
.package(url: "https://github.com/SwiftDuet/SwiftDuet.git", from: "1.9.0"),

// In your target dependencies
.product(name: "SwiftDuet", package: "SwiftDuet"),
```

### Teach your AI agent

SwiftDuet's [agent skills](skills) teach AI coding agents how to lay out, write, test, package and troubleshoot SwiftDuet applications. Install them with [skills.sh](https://skills.sh), which works with most agents, such as Codex, Cursor or GitHub Copilot:

```bash
npx skills add SwiftDuet/SwiftDuet
```

To update them later:

```bash
npx skills update
```

In Claude Code, you can also install them as a plugin:

```text
/plugin marketplace add SwiftDuet/SwiftDuet
/plugin install swiftduet@swiftduet
```

The plugin takes the skills' changes with each SwiftDuet release. To update it, run these in a terminal, then restart Claude Code:

```bash
claude plugin marketplace update swiftduet
claude plugin update swiftduet@swiftduet
```

## What are cassettes?

A **cassette** is an archive format—like `tar` or `zip`, but designed specifically to hold web frontends:

- **Extremely simple.** You don't add extra code for features you don't need, and you add none at all if you don't use cassettes.
- **Minimal metadata.** Each entry keeps its MIME type so the web engine knows what the file is, without storing dates or access permissions.
- **Small and fast.** Files are compressed with LZ4 using one shared dictionary—so even small files compress well—and decompress roughly as fast as a fast SSD can read.

Your application can read a `.cassette` file from disk, or embed it inside its executable or one of its libraries. Read the [Cassette documentation](Documentation/Cassette.md) to learn more.

**Cassettes are completely optional.** You can store your frontend however you like: as loose files on disk, in a `.zip` file, on a remote server or generated by your own code. SwiftDuet uses a `Page` protocol that answers requests for files as a web server would—write your own implementation, or use a built-in one such as `LocalPage` to serve a directory on disk.

## What do the version numbers mean?

SwiftDuet follows [Semantic Versioning](https://semver.org) (SemVer). With SemVer, the version number (`MAJOR.MINOR.PATCH`) tells you what to expect when you update:

| Number | Example | Increments when… | Your code |
|---|---|---|---|
| `MAJOR` | `1.4.2` → `2.0.0` | The public API changes in a way that breaks older code | May need changes |
| `MINOR` | `1.4.2` → `1.5.0` | New backwards-compatible functionality is added | Keeps working |
| `PATCH` | `1.4.2` → `1.4.3` | Only backwards-compatible fixes are made | Keeps working |

When a number goes up, the numbers after it reset to zero.

SwiftDuet's **public API** is everything your project uses from it: the public types and functions in Swift, the `be` bridge object that connects a page to its window, and the commands, options and files of `sd-cli`. How SwiftDuet works inside is not part of the public API and can change in any release.

In `Package.swift`, `from: "1.9.0"` accepts any version before `2.0.0`, so updates won't break your code by surprise—you choose when to move to a new `MAJOR`. See the GitHub [release notes](https://github.com/SwiftDuet/SwiftDuet/releases) for what changed in each version.

### When we break the API

SemVer says how to number a breaking change, not how often to make one. Many projects avoid breaking changes for as long as possible, keeping old design mistakes for years so nobody has to update their code. We are less conservative: when there is a good reason—such as a design that turned out to be wrong, or a simpler way to do the same thing—we break the public API and release a new `MAJOR`.

Breaking an API costs much less today than it used to. The real cost was always migration: finding every place that used the old API and changing it by hand. Today's AI tools handle code migration quickly and reliably, so you pay a small cost once while a better API helps you every day afterwards.

We never break the API without a reason, and we never hide it when we do. The `MAJOR` version signals the change, and the release notes include a migration guide explaining what changed and how to update—whether you follow it yourself or hand it to your AI tool.

## I want to contribute to SwiftDuet

Contributions are welcome—see [CONTRIBUTING.md](CONTRIBUTING.md).

To learn how SwiftDuet works inside, start with the [Architecture Summary](Documentation/ArchitectureSummary.md), then read [Architecture and Design](Documentation/ArchitectureDesign.md) and the [design decisions](Documentation/Decisions.md) behind it.

## License

SwiftDuet is released under the [MIT License](LICENSE). You may use, change and distribute it as long as you keep its copyright notice and the text of the license.

### Use in closed-source applications

You can use SwiftDuet in closed-source applications, commercial ones included, without paying, asking for permission or publishing your code.

You only need to include the relevant license files with your application: SwiftDuet's own license, and those of the third-party code SwiftDuet brings with it. `sd-cli bundle` copies the ones your application needs automatically; if you distribute your application another way, take them from the [`Licenses`](Licenses/README.md) directory, which has the files for each platform.
