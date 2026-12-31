# Cassette — Pages Embedded in the Executable

A cassette is a single file that holds all the files of a web page: HTML, JavaScript, CSS, images, fonts, video. An application can embed cassettes in its executable, and its windows then show their pages straight from there, with no frontend files on disk. This is the recommended way of distributing a frontend, above all for its security on Windows and Linux.

Sections 1 to 6 are for using cassettes. Sections 7 and 8 are for working on SwiftDuet itself, or for reading the format with another program.

1. [Why use a cassette](#1-why-use-a-cassette)
2. [Embedding a page, step by step](#2-embedding-a-page-step-by-step)
3. [Other ways to use cassettes](#3-other-ways-to-use-cassettes)
4. [The tool: `sd-cli cassette`](#4-the-tool-sd-cli-cassette)
5. [The Swift interface](#5-the-swift-interface)
6. [How a page is served](#6-how-a-page-is-served)
7. [How it works](#7-how-it-works)
8. [The file format](#8-the-file-format)
9. [Limits](#9-limits)

## 1. Why use a cassette

A cassette embedded in the executable is the recommended way of distributing an application's frontend. The first reason is security.

**The frontend is code of the application.** Its scripts call the window's Swift methods through the bridge, and see all that the user does in the page. Whoever can change `app.js` can therefore act in the application's name, with its permissions. The `Content-Security-Policy` doesn't stop them, because the changed script still comes from the application's own origin.

**Loose files can be changed unnoticed, above all on Windows and Linux.** What protects them depends on the system:

| System | Loose files, shown by a `LocalPage` | A cassette embedded in the executable |
|---|---|---|
| macOS | The signature of an `.app` covers every file in it, so a change breaks it. Outside an `.app`, as with a command-line tool, it covers only the executable. | The signature covers the frontend, in an `.app` or outside one. |
| Windows | A signature covers one executable or DLL, not the files beside it. The frontend can be changed, and the application still has its publisher's valid signature. | The signature covers the frontend, so a change breaks it, and protections such as Smart App Control can act on that. |
| Linux | The system checks no signature when an application runs, and any text editor can change the frontend. | There's still no signature to check, but the frontend can't be changed without changing the executable, so the executable's permissions, or a checksum of it, protect both. |

**On Windows and Linux, the files are also easier to reach.** Applications there are often in a folder that belongs to the user, such as one unpacked from a zip, or one in `%LOCALAPPDATA%` or `~/.local`. Any program that the user runs can change what's in it, without an administrator's rights. With `Packaging: wrappe` ([sd-cli bundle for Windows](https://swiftduet.github.io/CLI-Tools/windows/) and [Linux](https://swiftduet.github.io/CLI-Tools/linux/)), that's always so: the executable unpacks the application into the user's local data the first time it runs, and afterwards checks only that the files exist, not that they're unchanged.

There are other reasons:

- **Only what was packed can be served.** No path, symbolic link or Windows device name leads from a cassette to the rest of the disk.
- **The application can be a single file**, such as a command-line tool that opens a window, or an executable copied to another machine.
- **The frontend always matches the Swift code**, since neither can be updated, moved or lost without the other.

A cassette has limits too:

- **It doesn't replace a signature.** On macOS and Windows, a changed executable is noticed only if it was signed: see `Signature` in the bundler documentation for [macOS](https://swiftduet.github.io/CLI-Tools/macos/) and [Windows](https://swiftduet.github.io/CLI-Tools/windows/).
- **It doesn't hide the frontend.** Anyone can extract the files from the executable, so keep passwords and keys out of them.
- **It protects the frontend only when it's embedded.** A cassette in a file of its own can be replaced as easily as loose files (section 3.2).

## 2. Embedding a page, step by step

This section follows the [model project organization](https://github.com/SwiftDuet/CreateAppAssistant/blob/main/Documentation/ModelProjectOrganization.md), for a cassette linked into the executable. Projects made with Create App Assistant can come with all of this set up, and the CassetteApp and SampleOAuthLogin samples use it.

This is how a page gets from its directory to a window:

```mermaid
flowchart LR
    page["Sources/Frontend/<br/>index.html<br/>assets/app.js<br/>assets/movie.mp4"]
    files["Main.cassette<br/>Main.cassette.c"]
    binary["the executable's data"]
    cassette["Cassette.embedded(#quot;Main#quot;)"]
    window["CassettePage → Window"]

    page -- "sd-cli cassette pack" --> files
    files -- "clang, #embed" --> binary
    binary -- "registered before main" --> cassette
    cassette --> window
```

- **Pack.** `sd-cli cassette` packs the page's directory into `Main.cassette`, and writes a small C file, `Main.cassette.c`.
- **Compile.** The C file makes clang copy the cassette into the executable.
- **Register.** When the application starts, the cassette registers itself under its name, `Main`.
- **Show.** The window's page is a `CassettePage`, which finds the cassette by that name.

### 2.1 Lay out the files

The frontend and its cassette are in two directories, both outside the application's own target, `Sources/AppName`:

```text
Sources/Frontend/              the files of the frontend, which sd-cli cassette packs
    index.html
    assets/
Sources/FrontendCassette/      a C target, which embeds the cassette
    .gitignore                 ignores *.cassette and *.cassette.c
    Main.cassette              written by sd-cli cassette
    Main.cassette.c            written by sd-cli cassette
    include/
        FrontendCassette.h     can be empty: SwiftPM needs the directory in a C target
```

Plain HTML and JavaScript are written directly in `Sources/Frontend`. A frontend with a build tool, such as Vite, has its source in `FrontendSource`, and is built into `Sources/Frontend`.

### 2.2 Declare the targets

`Sources/Frontend` isn't a target, so `Package.swift` doesn't mention it:

```swift
.target(
    name: "FrontendCassette",
    dependencies: [.product(name: "Cassette", package: "SwiftDuet")]
),
.executableTarget(name: "AppName", dependencies: [
    .product(name: "SwiftDuet", package: "SwiftDuet"),
    .product(name: "Cassette", package: "SwiftDuet"),
    "FrontendCassette",
]),
```

### 2.3 Pack

From the project's directory:

```bash
swift run sd-cli cassette pack Sources/Frontend --output Sources/FrontendCassette/Main.cassette --c-source
```

In the model organization, `Scripts/Run.py` and `Scripts/Distribute.py` do this, after building the frontend if it needs it, and before building the application.

Pack before the first build, and again whenever a page changes: SwiftPM 6.4 can't do it as part of the build, because it doesn't compile C files that a build-tool plugin generates. Packing every time is cheap, since a cassette whose files haven't changed is left as it is.

The cassette and its C file are generated, so they aren't committed: each developer and the continuous integration pack them.

### 2.4 Show the page

```swift
import Cassette
import SwiftDuet

final class LibraryWindow: Window {
    override var page: any Page {
        CassettePage(embedded: "Main")
    }
}

final class SettingsWindow: Window {
    override var page: any Page {
        CassettePage(embedded: "Main", index: "settings/index.html")
    }
}

let library = LibraryWindow(title: "Library")
```

`CassettePage()`, without a name, shows the cassette `Main`.

## 3. Other ways to use cassettes

### 3.1 Several pages

One cassette can hold several pages, each in a directory of its own, such as `Sources/Frontend/settings`. A window chooses its page with `index`, as `SettingsWindow` does above.

A page can also have a cassette of its own: pack its directory into another cassette in `Sources/FrontendCassette`, such as `Settings.cassette`, and show it with `CassettePage(embedded: "Settings")`.

### 3.2 A cassette that isn't embedded

A cassette can also be read from a file, such as one beside the executable or one that was downloaded, with `Cassette(contentsOf:)`, which maps the file into memory. `Cassette(data:)` reads one from bytes. The window keeps the cassette and gives it to its page:

```swift
final class HelpWindow: Window {
    let cassette: Cassette

    override var page: any Page {
        CassettePage(cassette, index: "help/index.html")
    }

    init(cassette: Cassette) {
        self.cassette = cassette
        super.init(title: "Help")
    }
}
```

Use this for pages that aren't part of the application, such as ones that it downloads, rather than for its own frontend. Outside a signed `.app`, a cassette in a file has no more protection than loose files: whoever can write to it can replace it, and reading it doesn't tell (section 7.4). Check one that was downloaded, by a signature or a digest, before showing it.

The model organization also allows the application's own cassette in its resource bundle, at `Sources/AppName/Frontend/Main.cassette`, read with `Cassette(contentsOf:)`. It has the same weakness on Windows and Linux, so prefer the embedded one.

### 3.3 A development server while developing

While you develop the application, a window can show the frontend from its development server, such as Vite's, with an `ExternalPage`. The page then updates as you edit it, nothing is packed, and the bridge still works. A trait of the application's package chooses between the two, so that the application you distribute has only the cassette:

```swift
traits: [.trait(name: "HotReloadable")],
```

```swift
override var page: any Page {
    #if HotReloadable
        ExternalPage(url: URL(string: "http://localhost:5173/")!)   // npm run dev
    #else
        CassettePage(embedded: "Main")
    #endif
}
```

- `swift build --traits HotReloadable` shows the development server.
- `swift build -c release` shows the cassette.

Try the cassette before distributing: SwiftDuet adds no `Content-Security-Policy` header to an `ExternalPage`, so a page can work there and not in the cassette.

The CassetteApp sample is set up this way: `Scripts/HotRun.py` starts Vite and runs the application with the trait, and `Scripts/Run.py` builds the frontend, packs it and runs the application with the cassette.

### 3.4 Packing from an application

An application that makes cassettes itself depends on the `CassettePacking` product too, imports it beside `Cassette`, and calls `Cassette.pack(_:to:)`.

## 4. The tool: `sd-cli cassette`

Run it from the project's directory with `swift run`, which uses the `sd-cli` of the SwiftDuet version that the project depends on:

```bash
swift run sd-cli cassette pack <directory> [-o <x.cassette>] [--c-source] [--name <name>] [--mime <ext>=<type>]... [-f] [--color auto|always|never] [-q|--quiet] [--json]
swift run sd-cli cassette list <x.cassette> [-l] [--color auto|always|never] [-q|--quiet] [--json]
swift run sd-cli cassette unpack <x.cassette> [-o <directory>] [-f] [--color auto|always|never] [-q|--quiet] [--json]
```

Errors are printed to standard error prefixed with `sd-cli: error:`, naming the file, and the tool exits with status 1. All three subcommands accept `--color <auto|always|never>`, `-q`/`--quiet` (suppresses progress lines), and `--json` (emits machine-readable JSON on standard output). Without `--json`, `list` writes raw unprefixed lines for piping.

### 4.1 `pack`

Packs every file of a directory and its subdirectories, following symbolic links and leaving out names that start with a dot, such as `.DS_Store`.

| Option | Effect |
|---|---|
| `-o`, `--output` | the cassette to write; by default, the directory's name with `.cassette`, beside the directory |
| `--c-source` | also writes the C file that embeds the cassette, beside it, with `.c` added to its name; a C file that's already right is left as it is |
| `--name` | the name that the C file registers; by default, the cassette's file name without `.cassette` |
| `--mime <ext>=<type>` | the MIME type for an extension, such as `md=text/markdown`; repeat it for each one |
| `-f`, `--force` | writes the cassette even if the one there already holds the same files |

If the cassette there already holds the same files (section 7.4), it's left as it is. A new one is written beside its place, the stored files a mebibyte at a time, and then moved there, so a failure leaves the old one untouched.

Packing stops with an error at:

- two names that differ only in their Unicode normalization;
- a name that can't be a path in a cassette, such as one with a backslash;
- a symbolic link that makes a cycle;
- a file that changes while it's being packed.

### 4.2 `list`

Prints the paths of the files. With `-l`, `--long`, it prints for each file its length, stored length, CRC-32, method (`stored` or `lz4`), MIME type and path, and then a summary:

```text
  1757336     461308  dc26baa4  lz4     text/javascript  bundle.js
     3660       3660  e1cf064b  stored  image/png  logo.png
200000000  200000000  02bfebac  stored  video/mp4  movie.mp4
3 files, 201760996 bytes, stored in 200464968; dictionary, 0 bytes
```

### 4.3 `unpack`

Writes the files into a directory, decompressed, creating the subdirectories. The directory is the cassette's name without `.cassette`, beside it, unless `-o` gives another.

If any of the files is already there, nothing is written, unless `-f`, `--force` is given. Each path is checked again to stay inside the directory, and each file's content is checked against its CRC-32.

### 4.4 The command plugin

```bash
swift package --allow-writing-to-package-directory sd-cli cassette [pack] [--target <name>]...
```

An alternative to `pack` for packages with another layout than the model organization's, in which the pages are inside the C target. It runs `pack --c-source` for every directory at the top of each cassette target, except `include`, which it creates if it's missing. `Sources/WebCassette/Main` gives `Main.cassette` and `Main.cassette.c`, beside it.

- The cassette targets are the C targets that depend on the `Cassette` product, or those named with `--target`. Name the target the first time, because SwiftPM leaves out a C target that has no C file yet.
- The target must exclude the pages' directories, as with `exclude: ["Main"]`, so that SwiftPM doesn't compile any `.c` or `.h` file among them.
- Other options, such as `--mime` and `--force`, are passed on to `pack`.

## 5. The Swift interface

```swift
public final class Cassette: Sendable, Hashable, CustomStringConvertible {   // equal when the same instance
    public static var embeddedNames: [String] { get }
    public static func embedded(_ name: String) -> Cassette?   // the same instance each time
    public convenience init(data: Data) throws                 // throws CassetteError
    public convenience init(contentsOf url: URL) throws        // mapped, not read whole
    public let paths: [String]
    public func contents(at path: String) -> Data?
    public func mimeType(at path: String) -> String?
    public var entries: [Cassette.Entry] { get }               // path, mimeType, length, storedLength, isCompressed, crc32
    public var dictionaryLength: Int { get }
    public func extract(to directory: URL, replacing: Bool = false) throws
}

public struct CassetteError: Error, Hashable, CustomStringConvertible {
    public let description: String
}

public struct CassettePage: Page {
    public let cassette: Cassette?             // nil if no embedded cassette had the name
    public let index: String                   // such as "index.html" or "settings/index.html"
    public let startQueryItems: [URLQueryItem]
    public init(_ cassette: Cassette, index: String = "index.html", queryItems: [URLQueryItem] = [],
                overrides: @escaping @Sendable (PageRequest) async throws -> PageResponse? = { _ in nil })
    public init(embedded name: String = "Main", index: String = "index.html", queryItems: [URLQueryItem] = [],
                overrides: @escaping @Sendable (PageRequest) async throws -> PageResponse? = { _ in nil })
}

public extension Cassette {                                 // in CassettePacking
    @discardableResult static func pack(_ directory: URL, to destination: URL,
                                        mimeTypes: [String: String] = [:], force: Bool = false) throws -> Bool
}
```

These are programming errors:

- a name that no embedded cassette has, given to a `CassettePage`;
- an index file that the cassette doesn't have, or an index that isn't a relative path;
- two embedded cassettes with the same name;
- an embedded cassette that can't be read.

A `CassettePage` without a cassette answers every request with `404 Not Found`.

## 6. How a page is served

A `CassettePage` follows the same rules as a `LocalPage`, with a directory of the cassette in place of one on disk. It serves the directory of its index file, with its subdirectories. The window starts at the index file's name, such as `be://be.localhost/index.html`, so that relative paths resolve beside the index file, followed by the page's `queryItems`, if it has any. (These are the page's `startPath` and `startQueryItems`, from the `Page` protocol.)

If the page has `overrides`, that closure is asked first about each request, on the main actor. It answers the request in code, or returns `nil` to leave it to the cassette, which answers so:

| Request | Answer |
|---|---|
| A file | the file, with the MIME type that the cassette records for it |
| A path with a query, such as `app.js?v=2` | the same file as without it, `app.js` |
| A `HEAD` | no body; nothing is copied |
| A range, as audio and video ask | `206 Partial Content`, with at most 1 MiB, or `416 Range Not Satisfiable` |
| A missing file, or a directory | `404 Not Found` |
| A path that leaves the index file's directory, with `..` or `%2e%2e`, or that has an encoded `/` (`%2F`) or NUL (`%00`) | `403 Forbidden` |
| A compressed file that LZ4 can't decompress to its length, or to the end of the range | `500 Internal Server Error` |

- Paths are compared as Swift compares strings, so a request in another Unicode normalization finds the same file.
- For text types without parameters, SwiftDuet adds `; charset=utf-8` to the MIME type.
- Requests are answered away from the main actor, so files that a page asks for at once are decompressed in parallel.
- For a range of a file stored uncompressed, only that part is copied out of the cassette. A compressed file is decompressed from its start to the end of the range; such a file is never media, and is at most 16 MiB.
- CRC-32s aren't checked when serving (section 7.4).

## 7. How it works

### 7.1 The modules

| Target | Product | Depends on | What it does |
|---|---|---|---|
| `Cassette` | library `Cassette` | `SwiftDuet`, `CassetteFormat`, `CassetteRegistry` | `Cassette` and `CassettePage`, the public interface |
| `CassettePacking` | library `CassettePacking` | `Cassette`, `CassetteFormat`, `CassetteWriting` | `Cassette.pack(_:to:)`, for the applications that make cassettes |
| `CassetteFormat` | — | `LZ4` | reads and unpacks the format |
| `CassetteWriting` | — | `CassetteFormat`, `MIMETypes`, `LZ4` | compresses the files, writes the format, and writes the C file |
| `CassetteRegistry` | — | — | in C, the list of the cassettes embedded in the executable |
| `MIMETypes` | — | — | the MIME types of file name extensions, shared with `SwiftDuet`'s `LocalPage` |
| `LZ4`, of the package `lz4` | library `LZ4` | — | LZ4's own library |
| `sd-cli` | executable | `CassetteFormat`, `CassetteWriting`, `SwiftDuetGenerator`, `SwiftDuetBundler`, ArgumentParser | its `cassette` subcommand: `pack`, `list` and `unpack` |
| `SwiftDuetCommand` | plugin | `sd-cli` | with `sd-cli cassette`, packs the directories of the package's cassette targets |

- **Cassettes are a module of their own**, so an application that doesn't use them doesn't carry them. `SwiftDuet` knows nothing of them: a `CassettePage` is one more type that conforms to the `Page` protocol.
- **Packing is a separate module** because the linker can't leave out public code that an application never calls. With `pack` in `Cassette`, every application that only showed a cassette would carry the compressor.
- **The tool doesn't depend on `SwiftDuet`**, so it builds without AppKit or WebView2.
- **LZ4 is the only foreign library.** It's the official one, version 1.11.1, unchanged, under the BSD 2-Clause license. It comes from SwiftDuet's fork ([SwiftDuet/lz4](https://github.com/SwiftDuet/lz4), branch `release`), which only adds a Swift package with an `LZ4` module. Cassettes use its block format and its high-compression compressor (`lz4.c`, `lz4hc.c` and their headers). The rest is a few hundred lines of Swift with Foundation, including the CRC-32.

### 7.2 Embedding

`pack --c-source` writes this file beside `Main.cassette`. It's named `Main.cassette.c`, not `Main.c`, which SwiftPM would take for an executable's entry point:

```c
// Generated by sd-cli cassette for the cassette Main.cassette. Don't edit it: pack the cassette again.

#include <stddef.h>

#pragma clang diagnostic ignored "-Wc23-extensions"

struct swiftduet_cassette_node {
    const char *name;
    const unsigned char *bytes;
    size_t length;
    struct swiftduet_cassette_node *next;
};

void swiftduet_cassette_register_v1(struct swiftduet_cassette_node *node);

_Alignas(16) static const unsigned char cassette[] = {
#embed "Main.cassette"
};

static struct swiftduet_cassette_node node = { "Main", cassette, sizeof cassette, NULL };

__attribute__((constructor, used)) static void register_cassette(void) {
    swiftduet_cassette_register_v1(&node);
}
```

- **The bytes.** `#embed`, from C23, makes clang copy the cassette into the executable's data without reading it as code. The compiler tracks the cassette as a dependency, so a new one makes SwiftPM compile the C file again, even when the C file itself is unchanged.
- **The registration.** The constructor runs before `main` and adds the cassette to the list in `CassetteRegistry`. The list only grows at its front, with atomic operations, so this is safe even for a library loaded later on another thread. Nothing calls the constructor by name, so `used` keeps the linker from leaving it out when it strips dead code.
- **The version in `_v1`.** The C file declares the registry's structure and function itself, so its target needs no headers. The `_v1` changes whenever their layout does, so a C file from another version of SwiftDuet fails to link rather than misbehave.
- **The lookup.** `Cassette.embedded(_:)` walks the list, reads the cassette's table the first time it's asked for, and gives the same instance afterwards. The cassette itself is never copied: each stored file is a range of the executable's read-only data.

### 7.3 Compressing

`pack` compresses each file as one LZ4 block, in parallel, always at LZ4's highest level, 12. LZ4 decompresses faster than a disk reads, and equally fast whatever the level, so only packing pays for the higher one.

Some files are stored as they are instead, and so can be read without copies, with a range being a simple slice:

- empty files;
- files longer than 16 MiB;
- files whose LZ4 block wouldn't be shorter;
- files of a type that's already compressed:
  - every `audio/` and `video/` type;
  - `image/png`, `image/apng`, `image/jpeg`, `image/gif`, `image/webp`, `image/avif`, `image/heic`, `image/heif`, `image/jxl`, `image/jp2`;
  - `font/woff`, `font/woff2`;
  - `application/zip`, `application/gzip`, `application/zstd`, `application/x-7z-compressed`, `application/x-bzip2`, `application/x-xz`, `application/vnd.rar`.

**The dictionary.** LZ4 compresses by referring back to bytes that came before, and a small file has few of them. A page has many small files, so its blocks share a dictionary: up to 64 KiB of bytes that each block can refer to as if they came right before it.

`pack` makes the dictionary from the starts of the files that it compresses, since these have much in common, such as `<!DOCTYPE html>`, license comments and imports:

1. It takes starts evenly across the files, of between 256 bytes and 4 KiB each, as many as fit.
2. It leaves out a start that the dictionary so far mostly holds already: one that LZ4 would compress against it to less than half of what it compresses to on its own. Alike files therefore don't fill the dictionary with the same bytes.
3. It compresses every file both with and without the dictionary, and keeps the dictionary only if the blocks with it, plus its own length, are shorter than the blocks without it.

### 7.4 Skipping a cassette that's up to date

`pack` leaves a cassette that already holds the directory's files as it is, so the executable isn't built again either. It compares the two in this order, and packs again at the first difference:

1. a file that the cassette has no entry for: a new file;
2. an entry that has no file: a removed file;
3. a file whose length differs from its entry's;
4. a file whose MIME type, from its extension or `--mime`, differs from its entry's;
5. a file whose CRC-32 differs from its entry's.

A renamed file is a new one and a removed one. The first four checks need only the cassette's table and the file system. Only the last reads the files, one at a time.

A changed file goes unnoticed with a chance of one in about four billion, which is acceptable for skipping work; `--force` writes the cassette anyway. How each file is stored isn't compared, since packing the same files always gives the same bytes.

**The CRC-32s are there for this comparison, not to protect reading.** Checking them when a cassette is opened would mean reading every file at every launch, and checking one when its file is read would take longer than decompressing it. LZ4 is safe without them: it never reads outside the block or writes outside the content, and refuses a block that doesn't decompress to the file's length. A block damaged in a way that still gives that length is served as it decompresses. Only `unpack` checks the CRC-32s. They're no protection against tampering either, since whoever changes a file can compute its new CRC-32: that's what the executable's signature is for (section 1).

## 8. The file format

This section specifies version 1 of the format.

### 8.1 Overview

A cassette has a header, an optional dictionary, a table that describes the files, and then the files' content:

```text
Header  0x4001   critical, u16 length
├─ Magic          0x4101   "CASSETTE"
├─ Version        0x4102   u16: 1
└─ Table length   0x4103   u64: the length of the table record's value
Dictionary  0xC004   critical, u64 length; optional
   the bytes that every LZ4 block may refer to, at most 65,536
Table   0xC002   critical, u64 length
├─ Entry          0x4201   one per file, sorted by path
│  ├─ Path            0x4301   UTF-8
│  ├─ MIME type       0x4302   ASCII
│  ├─ Method          0x4303   u8
│  ├─ Offset          0x4304   u64: where the stored content starts in the data
│  ├─ Stored length   0x4305   u64: the bytes that it takes in the data
│  ├─ Length          0x4306   u64: the file's original length
│  └─ CRC-32          0x0307   u32: the CRC-32 of the file's original content
└─ Entry …
Data    0xC003   critical, u64 length
   the files' stored content, one after the other, in the order of the table
```

Every part is a **record**: a tag, a length and a value (TLV). The value of some records, such as the table, is itself a sequence of records. Every integer is unsigned and big-endian.

Nothing in a cassette depends on the time or the machine, so packing the same files gives the same bytes: builds are reproducible.

### 8.2 Records

| Field | Size in bytes | Content |
|---|---:|---|
| tag | 2 | what the record is |
| length | 2 or 8 | the length of the value, in bytes |
| value | length | the record's content |

The tag's two highest bits are flags:

| Bit | Name | When set | When clear |
|---:|---|---|---|
| 15 | long | the length is a `u64`, for the parts that can be large | the length is a `u16` |
| 14 | critical | a reader that doesn't know the tag refuses the cassette | a reader that doesn't know the tag skips the record, by its length |

The critical bit lets the format grow. A field that older readers can ignore is added as a record that isn't critical; a change that would make them misread the cassette, as a critical one.

**Order and place.**

- The header, the dictionary, the table and the data come in that order. Only the dictionary is optional.
- Within the header and within an entry, a writer writes the records in the order of section 8.1, but a reader accepts any order. Each of them is required, and appears only once.
- A known record is allowed only where section 8.1 puts it. Anywhere else, such as a path in the header or a CRC-32 in the table, it makes the cassette malformed, critical or not.
- Unknown records may appear inside the header, the table and the entries, and after the data record.

### 8.3 Header

| Tag | Record | Value |
|---|---|---|
| `0x4101` | Magic | `CASSETTE` in ASCII, 8 bytes |
| `0x4102` | Version | `u16`, 1 |
| `0x4103` | Table length | `u64`, the length of the table record's value, which must match it |

A cassette is recognized by its first bytes: `40 01`, the header's tag; then the header's length, 2 bytes; then `41 01 00 08 43 41 53 53 45 54 54 45`, the magic record.

### 8.4 Dictionary

The bytes that every LZ4 block may refer to as if they came right before it. It has at most 65,536 bytes, since LZ4's matches reach no further back. Section 7.3 describes how `pack` makes it.

### 8.5 Table and entries

The table has one entry record for each file. The entries are sorted by the bytes of their paths. Each entry has these records:

| Tag | Record | Value |
|---|---|---|
| `0x4301` | Path | the file's path, in UTF-8 |
| `0x4302` | MIME type | the file's `Content-Type`, in ASCII |
| `0x4303` | Method | `u8`, how the content is stored (section 8.6) |
| `0x4304` | Offset | `u64`, where the stored content starts, counted from the first byte of the data record's value; the first file's is 0 |
| `0x4305` | Stored length | `u64`, the bytes that the stored content takes |
| `0x4306` | Length | `u64`, the file's original length |
| `0x0307` | CRC-32 | `u32`, of the file's original content, before any compression; not critical |

An entry's value has a `u16` length and its other records take 57 bytes of it, so the path and the MIME type together take at most 65,478 bytes.

**Path.** Relative, such as `assets/app.js`:

- `/` separates its components, none of which is empty, `.` or `..`;
- it has no `\` or NUL;
- it's in Unicode's normalization form C;
- no two entries have the same path;
- directories have no entries, and no entry's path is a directory of another's, as `a` is of `a/b`.

**MIME type.** Such as `text/javascript` or `text/html; charset=iso-8859-1`: printable ASCII (`0x20`–`0x7E`), not empty. `pack` takes it from the `--mime` option, or from the file name's extension with the table that `LocalPage` uses; an extension that the table doesn't have is `application/octet-stream`. Unlike `LocalPage`, `pack` never asks the system's type database, which differs between machines, so that the same files give the same cassette everywhere.

**CRC-32.** The usual one, of zlib, PNG and ZIP: the reflected polynomial `0xEDB88320`, an initial value of `0xFFFFFFFF` and a final inversion. The CRC-32 of `123456789` is `0xCBF43926`.

### 8.6 Data and methods

The data record holds the files' stored content, in the order of the table. Contents never overlap: each starts at or after the end of the one before it, and ends within the data. A writer leaves no gaps between them.

| Method | Name | Content |
|---:|---|---|
| 0 | stored | the file as it is; the stored length equals the length |
| 1 | lz4 | one LZ4 block, which decompresses to exactly the length, and may refer to the dictionary |
| 2–255 | — | reserved |

An LZ4 block is a raw block of LZ4's block format, without the headers or checksums of its frame format. Neither of its lengths is 0, the stored length is at most 2³¹ − 1, and the length is at most `0x7E000000`, LZ4's limit. `LZ4_compress_HC_continue` writes it. `LZ4_decompress_safe_usingDict` reads it, or `LZ4_decompress_safe_partial_usingDict` when only its start is needed.

### 8.7 What a reader checks

A reader checks the whole structure when it opens a cassette, so that a damaged one is refused at once rather than answered wrongly later. It doesn't read the files' content. It refuses a cassette as **unsupported** if it may be from a newer version of the format, and as **malformed** if it's wrong.

Unsupported:

- a version other than 1;
- a critical record that the reader doesn't know, anywhere;
- an unknown method.

Malformed:

| Part | Problem |
|---|---|
| Records | A record whose value doesn't fit in the cassette or in its parent record |
| | A known record missing, twice in the same record, or of the wrong size |
| | A known record outside its place |
| Header | A first record that isn't the header, or no magic, or another one |
| Dictionary | More than 65,536 bytes |
| Table | A table that doesn't follow the header (or the dictionary, if there's one), or whose length differs from the header's |
| | Entries out of order, or two with the same path |
| | An entry whose path is a directory of another's, such as `a` and `a/b` |
| Entries | A path that isn't valid UTF-8, or breaks the rules of section 8.5 |
| | A MIME type that's empty or not printable ASCII |
| | A stored entry whose stored length differs from its length |
| | An LZ4 entry with a length or stored length of 0, a stored length over 2³¹ − 1, or a length over `0x7E000000` |
| | An offset or a length too large for the platform |
| Data | A data record that doesn't follow the table, or a second header, dictionary, table or data |
| | Content before the end of the entry before it, or past the end of the data |

### 8.8 An example

A cassette of a directory with two files, `app.js` (`go()`) and `index.html` (`<p>Hi</p>`), takes 229 bytes. Both files are too short for LZ4 to shorten, so they're stored, and the cassette has no dictionary. The column on the right names each record, with its length in brackets and then its value:

```text
00000000: 4001 001e 4101 0008 4341 5353 4554 5445  @...A...CASSETTE   Header (30) · Magic (8) CASSETTE
00000010: 4102 0002 0001 4103 0008 0000 0000 0000  A.....A.........   Version (2) 1 · Table length (8)
00000020: 00a2 c002 0000 0000 0000 00a2 4201 004e  ............B..N   162 · Table, long (162) · Entry (78)
00000030: 4301 0006 6170 702e 6a73 4302 000f 7465  C...app.jsC...te   Path (6) app.js · MIME type (15)
00000040: 7874 2f6a 6176 6173 6372 6970 7443 0300  xt/javascriptC..   text/javascript · Method
00000050: 0100 4304 0008 0000 0000 0000 0000 4305  ..C...........C.   (1) 0 · Offset (8) 0 · Stored length
00000060: 0008 0000 0000 0000 0004 4306 0008 0000  ..........C.....   (8) 4 · Length (8)
00000070: 0000 0000 0004 0307 0004 dbd1 aa7d 4201  .............}B.   4 · CRC-32 (4) dbd1aa7d · Entry
00000080: 004c 4301 000a 696e 6465 782e 6874 6d6c  .LC...index.html   (76) · Path (10) index.html
00000090: 4302 0009 7465 7874 2f68 746d 6c43 0300  C...text/htmlC..   MIME type (9) text/html · Method
000000a0: 0100 4304 0008 0000 0000 0000 0004 4305  ..C...........C.   (1) 0 · Offset (8) 4 · Stored length
000000b0: 0008 0000 0000 0000 0009 4306 0008 0000  ..........C.....   (8) 9 · Length (8)
000000c0: 0000 0000 0009 0307 0004 6a9b d753 c003  ..........j..S..   9 · CRC-32 (4) 6a9bd753 · Data
000000d0: 0000 0000 0000 000d 676f 2829 3c70 3e48  ........go()<p>H   long (13) · app.js at 0, index.html at 4
000000e0: 693c 2f70 3e                             i</p>
```

### 8.9 Changing the format

| Change | How it's made |
|---|---|
| A field that a reader may ignore | a record that isn't critical; the version stays |
| A change that a reader of version 1 would misread | a critical record, or a new version |
| A new method | the version stays: a reader that doesn't know the method refuses the cassette as unsupported |

## 9. Limits

- **File size:** offsets and lengths go up to 2⁶³ − 1 bytes on 64-bit platforms.
- **Compiler:** embedding needs `#embed`, so clang 19 or later, which every Swift 6.4 toolchain has.
- **Memory while compiling:** clang takes about four times the cassette's size: some 1.2 GB for 300 MB.
- **Packing isn't part of the build** until SwiftPM compiles C files that build-tool plugins generate.
