# Cassette — Pages Embedded in the Executable

A cassette is an archive of the files of one or more pages (HTML, JavaScript, CSS, images, fonts, video) in a small format of SwiftDuet's own, with most files compressed with LZ4. An application embeds its cassettes in its executable, and a window shows a page straight from one, without a single file on disk. This document introduces the system, how it's used and how it works, and specifies the file format.

## 1. The idea

A `LocalPage` serves a frontend from a directory on disk, usually inside the application's bundle. That's enough for most applications, but some want the whole application in one file: a command-line tool that opens a window, an executable copied to another machine, or an application that shouldn't let its frontend be edited beside it. A cassette carries the frontend inside the executable instead.

```mermaid
flowchart LR
    page["Sources/WebCassette/Main/<br/>index.html<br/>assets/app.js<br/>assets/movie.mp4"]
    files["Main.cassette<br/>Main.cassette.c"]
    binary["the executable's data"]
    cassette["Cassette.embedded(#quot;Main#quot;)"]
    window["CassettePage → Window"]

    page -- "sd-cli cassette pack" --> files
    files -- "clang, #embed" --> binary
    binary -- "registered before main" --> cassette
    cassette --> window
```

Cassettes are optional. They're in a module of their own, `Cassette`, which an application imports only if it embeds pages; `SwiftDuet` knows nothing of them. A `CassettePage` is one more conformance to the `Page` protocol, served by SwiftDuet under the same rules as every other page.

## 2. The decisions behind it

- **The bytes enter the executable through the C compiler.** A generated C file embeds the cassette with C23's `#embed`. Clang copies the file into the executable's data without reading it as code, so a cassette of hundreds of mebibytes compiles in a second or two, the same way on macOS, Windows and Linux. Swift can't do this: the compiler takes minutes, and gigabytes of memory, over an array or a string literal of that size. The linker's own ways of adding data (`-sectcreate`, resource scripts, `objcopy`) differ on every platform and need `unsafeFlags`, which SwiftPM refuses in dependencies; appending the archive to the end of the executable breaks its code signature.
- **TLV records, big-endian.** Every part of a cassette is a record with a tag, a length and a value. A reader skips the records it doesn't know, unless the tag marks them critical, so the format can grow without breaking older readers.
- **One foreign library, LZ4's own.** The format is read and written by a few hundred lines of Swift with Foundation, and its checksum is SwiftDuet's own CRC-32. Compression is LZ4's official library, version 1.11.1, of which the cassette uses the block format and the high-compression compressor: `lz4.c`, `lz4hc.c` and their headers, unchanged, from SwiftDuet's fork of LZ4 ([SwiftDuet/lz4](https://github.com/SwiftDuet/lz4), branch `release`), which adds a Swift package with an `LZ4` module, under the BSD 2-Clause licence.
- **Read in place.** An embedded cassette is never copied: its table is read when it's first asked for, and each stored file is a range of the executable's read-only data.
- **LZ4, at its highest level.** LZ4 decompresses faster than a disk reads, and as fast at every level, so `pack` always compresses at the highest, 12: only packing pays for it, and an unchanged cassette isn't packed again. Each file is one block. The blocks share one dictionary, made of the starts of the files, since a page's files are many and small.
- **Media stay as they are.** Images, fonts, audio and video of types that are already compressed, and files over 16 MiB, are stored as they are, so that they're read without copies and media ranges are simple slices.
- **Packing is skipped when nothing changed.** Each file's entry records its CRC-32. `pack` leaves a cassette that already holds the same files as it is, so that neither the cassette nor the executable is built again.

## 3. Using it

### 3.1 The package

The cassettes and their C files live in a C target of the application's package, which depends on the `Cassette` product. Each directory at the top of that target becomes a cassette named after it.

```text
Sources/WebCassette/
    Main/                  the files of a page, excluded from the target
    Settings/              another page, another cassette
    Main.cassette          written by sd-cli cassette
    Main.cassette.c        written by sd-cli cassette
    Settings.cassette
    Settings.cassette.c
    include/               SwiftPM needs it in a C target; created if missing
```

```swift
.target(
    name: "WebCassette",
    dependencies: [.product(name: "Cassette", package: "SwiftDuet")],
    exclude: ["Main", "Settings"]
),
.executableTarget(name: "App", dependencies: [
    .product(name: "SwiftDuet", package: "SwiftDuet"),
    .product(name: "Cassette", package: "SwiftDuet"),
    "WebCassette",
]),
```

Excluding the directories of the pages keeps SwiftPM from compiling any `.c` or `.h` files among them.

### 3.2 Packing

The command plugin packs every directory of the package's cassette targets, which are the C targets that depend on the `Cassette` product:

```bash
swift package --allow-writing-to-package-directory sd-cli cassette
```

SwiftPM leaves out a C target that has no C file yet, so the first time, before any cassette exists, name the target:

```bash
swift package --allow-writing-to-package-directory sd-cli cassette --target WebCassette
```

Pack again whenever a page changes, or let the frontend's own build do it, for example at the end of `npm run build`. A cassette whose files haven't changed is left as it is, so packing is cheap to run every time. SwiftPM 6.4 doesn't compile C files that a build-tool plugin generates, so packing can't happen on every build yet.

The cassettes and their C files can be committed, or the cassettes ignored and packed by each developer and by the continuous integration. The C file changes only with the cassette's name.

### 3.3 Showing a page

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

`CassettePage()` is the cassette `Main`. A cassette read from a file is given to `CassettePage(_:index:)`, kept by the window that shows it:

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

While the application is developed, it can show the frontend from its development server instead, with an `ExternalPage`, which has the bridge too: the page updates as it's edited, with the server's hot module replacement, such as Vite's, and nothing is packed. A trait of the application's package chooses, so that the application that's distributed embeds only the cassette:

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

`swift build --traits HotReloadable` shows the development server; `swift build -c release` shows the cassette. An `ExternalPage` gets no `Content-Security-Policy` header from SwiftDuet, so try the cassette before distributing. The CassetteApp sample does this: `Scripts/HotRun.py` starts Vite and runs the application with the trait, and `Scripts/Run.py` packs the page and runs the application with the cassette.

A cassette can hold several pages, each in a directory of its own, or each page can have a cassette of its own. A cassette can also be read from a file, such as one beside the executable or downloaded, with `Cassette(contentsOf:)`, which maps the file into memory, or from bytes with `Cassette(data:)`.

## 4. The pieces

| Target | Product | Depends on | What it does |
|---|---|---|---|
| `Cassette` | library `Cassette` | `SwiftDuet`, `CassetteFormat`, `CassetteRegistry` | `Cassette` and `CassettePage`, the public interface |
| `CassettePacking` | library `CassettePacking` | `Cassette`, `CassetteFormat`, `CassetteWriting` | `Cassette.pack(_:to:)`, for the applications that make cassettes |
| `CassetteFormat` | — | `LZ4` | the format; reads and unpacks it |
| `CassetteWriting` | — | `CassetteFormat`, `MIMETypes`, `LZ4` | compresses the files and writes the format; writes the C file |
| `LZ4`, of the package `lz4` | library `LZ4` | — | LZ4's library, 1.11.1, unchanged, from SwiftDuet's fork: the block format and the high-compression compressor |
| `CassetteRegistry` | — | — | in C, the list of the cassettes embedded in the executable |
| `MIMETypes` | — | — | the MIME types of file name extensions, shared with `SwiftDuet`'s `LocalPage` |
| `sd-cli` | executable | `CassetteFormat`, `CassetteWriting`, `SwiftDuetGenerator`, `SwiftDuetBundler`, ArgumentParser | its `cassette` subcommand: `pack`, `list` and `unpack` |
| `SwiftDuetCommand` | plugin | `sd-cli` | with `sd-cli cassette`, packs the directories of the package's cassette targets |

The tool doesn't depend on `SwiftDuet`, so it builds without AppKit or WebView2.

Packing is in a module of its own because the linker can't leave out public code that an application never calls: with `pack` in `Cassette`, every application that showed a cassette carried the compressor. An application that packs cassettes depends on the `CassettePacking` product and imports it beside `Cassette`.

### 4.1 Public interface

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

## 5. How embedding works

`sd-cli cassette pack --c-source` writes, beside `Main.cassette`, a C file named `Main.cassette.c` (not `Main.c`, which SwiftPM would take for an executable's entry point):

```c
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

__attribute__((constructor)) static void register_cassette(void) {
    swiftduet_cassette_register_v1(&node);
}
```

- `#embed` names the cassette beside the C file, and the compiler's dependency tracking follows it: a new cassette makes SwiftPM compile the C file again, even when the C file itself is unchanged.
- The constructor runs before `main`, and adds the cassette to the registry in `CassetteRegistry`: a list that only grows at its front, with atomic operations, so it's safe even for a library loaded later on another thread.
- The C file declares the registry's structure and function itself, so the target that holds it needs no headers. The version in the function's name, `_v1`, changes whenever their layout does, so that a C file from another version of SwiftDuet fails to link rather than misbehave.
- `Cassette.embedded(_:)` walks the list, reads the cassette the first time it's asked for, and gives the same instance afterwards. Two cassettes with the same name, and one that can't be read, are programming errors.

## 6. Serving a page

A `CassettePage` serves the directory of its index file within the cassette, with its subdirectories, as a `LocalPage` serves a directory on disk:

- The window starts at the index file's name, such as `be://be.localhost/index.html`, through `Page.startPath`, so that relative paths resolve beside it, with the query of the page's `queryItems`, if it has any, through `Page.startQueryItems`.
- The page's `overrides`, if it has any, is asked first about each request, on the main actor, and answers it in code or returns `nil` to leave it to the cassette.
- A request's query doesn't change which file answers it: `app.js?v=2` is `app.js`.
- Each file is served with the MIME type that the cassette records for it.
- A missing file, or a directory: `404 Not Found`.
- A path that leaves the index file's directory, with `..`, `%2e%2e`, an encoded `/` (`%2F`) or NUL (`%00`): `403 Forbidden`.
- A `HEAD` gets no body, and copies nothing.
- A range, as audio and video ask: `206 Partial Content` with at most 1 MiB, or `416 Range Not Satisfiable`. Only the part sent is copied out of the cassette, for a stored file; a compressed one, which is at most 16 MiB and not a medium, is decompressed from its start to the end of the part.
- Each request is answered away from the main actor, so the files that a page asks for at once are decompressed in parallel.
- A compressed file whose block LZ4 can't decompress to the file's length, or to the end of the part that's asked for: `500 Internal Server Error`. Its CRC-32 isn't checked (section 7.7).
- An index file that the cassette doesn't have, an index that isn't a relative path, and a name that no embedded cassette has are programming errors. Without a cassette, the page answers every request with 404.

Paths are compared as Swift compares strings, so a request in another Unicode normalisation finds the same file.

## 7. The file format

### 7.1 Records

A cassette is made of TLV records, all the way down: each record is a tag, a length and a value, and the value of some records is itself a sequence of records. Every integer is unsigned and big-endian.

| Field | Size | Content |
|---|---:|---|
| tag | 2 | what the record is |
| length | 2 or 8 | the length of the value, in bytes: a `u64` when bit 15 of the tag is set, a `u16` otherwise |
| value | length | the record's content |

The tag's two highest bits are flags, so that a reader can deal with a record it doesn't know:

| Bit | Meaning when set |
|---:|---|
| 15 | **long**: the length is a `u64`; otherwise a `u16` |
| 14 | **critical**: a reader that doesn't know the tag refuses the cassette. A reader skips any other tag that it doesn't know, by its length. |

A record therefore takes 4 bytes plus its value, or 10 for a long one. Small values, such as a path or a number, have a `u16` length; the table and the data, which can be large, have a `u64` one. A field can be added to the format without breaking the readers that came before, as a record that isn't critical, and a change that would make them misread a cassette, as a critical one.

Nothing in a cassette depends on the time or the machine, so packing the same files gives the same bytes: builds are reproducible.

### 7.2 Layout

A cassette is three or four records, one after the other, in this order:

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

Records that a reader doesn't know may follow the data record, and may appear inside the header, the table and the entries: those that aren't critical are skipped. A record that the reader knows belongs only where the tree above puts it: one anywhere else, such as a path in the header or a CRC-32 in the table, makes the cassette malformed, critical or not. The known records of the header and of an entry may come in any order, but each only once, and they're all required. A writer writes them in the order above.

### 7.3 Header

The header comes first, so that a cassette is told apart by its first bytes: `40 01`, the header's tag, then its length, then `41 01 00 08 43 41 53 53 45 54 54 45`, the magic record.

| Tag | Record | Value |
|---|---|---|
| `0x4101` | Magic | `CASSETTE` in ASCII, 8 bytes |
| `0x4102` | Version | `u16`, 1 |
| `0x4103` | Table length | `u64`, the length of the table record's value, which must match it |

### 7.4 Table and entries

The table follows the header. Its value is an entry record for each file. Each entry's records describe one file:

| Tag | Record | Value |
|---|---|---|
| `0x4301` | Path | the file's path, in UTF-8 |
| `0x4302` | MIME type | the file's `Content-Type`, in ASCII |
| `0x4303` | Method | `u8`, how the content is stored (section 7.5) |
| `0x4304` | Offset | `u64`, where the stored content starts, counted from the first byte of the data record's value |
| `0x4305` | Stored length | `u64`, the bytes that the stored content takes |
| `0x4306` | Length | `u64`, the file's original length |
| `0x0307` | CRC-32 | `u32`, of the file's original content (section 7.7). Not critical: a reader needn't know it. |

The offsets count from the end of the table, after the data record's own tag and length: the first file's offset is 0.

**Paths.** A path is relative, such as `assets/app.js`, with `/` between its components. It's in Unicode's normalisation form C; it has no empty component, no `.` or `..`, and no `\` or NUL. The entries are sorted by the bytes of their paths, and no two have the same path. A directory has no entry of its own, and no entry's path is a directory of another's, as `a` is of `a/b`.

**MIME types.** A MIME type is the file's `Content-Type`, such as `text/javascript` or `text/html; charset=iso-8859-1`: printable ASCII (`0x20`–`0x7E`), not empty. `pack` records it from the file name's extension, with the table that `LocalPage` uses, or as its `--mime` option says. Unlike `LocalPage`, it never falls back on the system's type database, which differs between machines: an extension that the table doesn't have is `application/octet-stream`, so that the same files give the same cassette everywhere. SwiftDuet adds `; charset=utf-8` to text types without parameters when it serves them.

An entry's value has a `u16` length, so its path and MIME type together take at most 65,535 bytes less the 57 of its other records.

### 7.5 Data and methods

The data follows the table. Its value is the files' stored content, one after the other. Each entry's content starts at or after the end of the content of the entry before it, and ends within the data; entries therefore never overlap, and their content is in the order of the table. A writer puts the files one right after the other, with no gaps.

| Method | Name | Content |
|---:|---|---|
| 0 | stored | the file as it is: the stored length equals the length |
| 1 | lz4 | one LZ4 block, in LZ4's block format, which decompresses to exactly the length; it may refer to the dictionary (section 7.6). Neither length is 0, the stored length fits in an `i32`, and the length is at most `0x7E000000`, LZ4's limit. |
| 2–255 | — | reserved |

An LZ4 block is the raw block of LZ4's block format, as `LZ4_compress_HC_continue` writes it and `LZ4_decompress_safe_usingDict` reads it, or `LZ4_decompress_safe_partial_usingDict` when only its start is needed, without the frame format's headers or checksums: the entry has the lengths, and the CRC-32.

`pack` stores a file as it is when it's empty, longer than 16 MiB, of a type that's already compressed (`image/png`, `image/apng`, `image/jpeg`, `image/gif`, `image/webp`, `image/avif`, `image/heic`, `image/heif`, `image/jxl`, `image/jp2`, `font/woff`, `font/woff2`, `application/zip`, `application/gzip`, `application/zstd`, `application/x-7z-compressed`, `application/x-bzip2`, `application/x-xz`, `application/vnd.rar`, and every `audio/` and `video/` type), or when its LZ4 block wouldn't be shorter. It compresses the others at LZ4's highest level, 12, in parallel.

### 7.6 Dictionary

The dictionary holds bytes that every LZ4 block may refer to as if they came right before it, so that small files, which have little to refer to in themselves, compress well. It's a record of its own, between the header and the table, and optional; a cassette has at most one, of at most 65,536 bytes, since LZ4's matches reach no further back.

`pack` makes it from the starts of the files that it compresses, taken evenly across them, of between 256 bytes and 4 KiB each, as many as fit: the starts of a page's files share much, such as `<!DOCTYPE html>`, licence comments and imports. A start that the dictionary so far already holds most of, which LZ4 would compress against it to less than half of what it compresses to on its own, is left out, so that alike files don't fill it with the same bytes. Every file is then compressed both with and without it, and the cassette has the dictionary only if the blocks with it, plus its own length, are shorter than the blocks without it.

### 7.7 CRC-32

Each entry's CRC-32 is that of its file's original content, before any compression. It's the usual CRC-32, that of zlib, PNG and ZIP: the reflected polynomial `0xEDB88320`, an initial value of `0xFFFFFFFF` and a final inversion. The CRC-32 of `123456789` is `0xCBF43926`.

The CRC-32s let `pack` tell that a cassette already holds a directory's files. It packs the cassette again at the first difference, checked in this order:

1. a file that the cassette has no entry for: a new file;
2. an entry that has no file: a removed file;
3. a file whose length, as the file system gives it, differs from its entry's;
4. a file whose MIME type, from its extension or `--mime`, differs from its entry's;
5. a file whose CRC-32 differs from its entry's.

The first four need only the table and the file system: no file is read. The CRC-32s are read last, one file at a time, and stop at the first that differs. A renamed file is a new one and a removed one. How each file is stored isn't compared: packing the same files always gives the same bytes. The chance of missing a change in a file's content is one in about four billion, acceptable for skipping work; `--force` writes the cassette anyway.

The CRC-32s are there to compare files, not to check a cassette as it's read: a reader checks none, neither when it opens a cassette, which would mean reading every file at every launch, nor when it reads a file, which would take longer than decompressing it. LZ4 reads a block safely, never outside the block or the content, and refuses one that doesn't decompress to the file's length; a block damaged in a way that still gives that length is served as it decompresses. `unpack` checks every file's CRC-32.

### 7.8 What a reader checks

A cassette is checked whole when it's opened, so that a damaged one is refused at once rather than answered wrongly later. The data record is skipped by its length: the files' content isn't read.

| Problem | Kind |
|---|---|
| A record whose value doesn't fit in the cassette or in its parent record | malformed |
| A first record that isn't the header, or no magic, or another one | malformed |
| A version other than 1 | unsupported |
| A dictionary longer than 65,536 bytes | malformed |
| A critical record that the reader doesn't know, anywhere | unsupported |
| A known record missing, twice in the same record, or of the wrong size | malformed |
| A known record outside its place, such as a path in the header or a CRC-32 in the table | malformed |
| A table that doesn't follow the header, or whose length differs from the header's | malformed |
| A data record that doesn't follow the table, or a second header, dictionary, table or data | malformed |
| A path that isn't valid UTF-8, or breaks the rules of section 7.4 | malformed |
| A MIME type that's empty or not printable ASCII | malformed |
| Entries out of order, or two with the same path | malformed |
| An entry whose path is a directory of another's, such as `a` and `a/b` | malformed |
| An unknown method | unsupported |
| Content before the end of the entry before it, or past the end of the data | malformed |
| A stored entry whose stored length differs from its length | malformed |
| An LZ4 entry with a length or stored length of 0, a stored length over `2³¹ − 1`, or a length over `0x7E000000` | malformed |
| An offset or a length too large for the platform | malformed |

### 7.9 An example

A cassette of a directory with `app.js` (`go()`) and `index.html` (`<p>Hi</p>`), of 229 bytes. Both files are too short for LZ4 to shorten, so they're stored, and the cassette has no dictionary:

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

### 7.10 Versions

A change that a reader of version 1 would misread raises the version, or comes as a critical record. A field that a reader may ignore comes as a record that isn't critical, without a new version. A new method doesn't raise the version either: a reader that doesn't know it refuses its entries as unsupported.

## 8. `sd-cli cassette`

```bash
sd-cli cassette pack <directory> [-o <x.cassette>] [--c-source] [--name <name>] [--mime <ext>=<type>]... [-f]
sd-cli cassette list <x.cassette> [-l]
sd-cli cassette unpack <x.cassette> [-o <directory>] [-f]
```

**`pack`** packs every file of the directory and its subdirectories, following symbolic links, except those whose names start with a dot, such as `.DS_Store`. The cassette is the directory's name with `.cassette`, beside it, unless `-o` gives another. Two names that differ only in their Unicode normalisation, a name that can't be a path (such as one with a backslash), and a symbolic link that makes a cycle stop it.

| Option | Effect |
|---|---|
| `-o`, `--output` | the cassette to write |
| `--c-source` | also writes the C file that embeds the cassette, beside it, with `.c` added to its name; a C file that's already right is left as it is |
| `--name` | the name the C file registers; by default the cassette's file name without `.cassette` |
| `--mime <ext>=<type>` | a MIME type for an extension, such as `md=text/markdown`; repeat it for each one |
| `-f`, `--force` | writes the cassette even if the one there already holds the same files |

If the cassette there already holds the files, by the checks of section 7.7, it's left as it is. Otherwise the files are compressed (section 7.5) and the cassette is written, the stored files a mebibyte at a time, beside its place first and then moved there, so a failure leaves the one before; a file that changes while it's packed stops it.

**`list`** prints the paths. With `-l`, `--long`, it also prints each file's length, stored length, CRC-32, method and MIME type, and a summary with the number of files, their length, what they take stored and the dictionary's length:

```text
  1757336     461308  dc26baa4  lz4     text/javascript  bundle.js
     3660       3660  e1cf064b  stored  image/png  logo.png
200000000  200000000  02bfebac  stored  video/mp4  movie.mp4
3 files, 201760996 bytes, stored in 200464968; dictionary, 0 bytes
```

**`unpack`** writes the files into a directory, the cassette's name without `.cassette` beside it unless `-o` gives another, creating the subdirectories, decompressing those that are compressed. Nothing is written if a file is already there, unless `-f`, `--force` is given. Each path is checked again to stay inside the directory, and each file's content against its CRC-32.

Errors are printed to the standard error, naming the file, and the tool exits with status 1.

**The command plugin**, `swift package --allow-writing-to-package-directory sd-cli cassette [pack] [--target <name>]...`, runs `pack --c-source` for every directory of the chosen targets (section 3.2), and passes its other options, such as `--mime` and `--force`, on to `pack`.

## 9. Limits

- Offsets and lengths go up to 2⁶³ − 1 bytes on 64-bit platforms. A file's path and MIME type together take at most 65,478 bytes.
- Files over 16 MiB are stored as they are: a compressed file is decompressed whenever it's served, from its start to the end of what's asked for. The dictionary takes at most 64 KiB.
- Embedding needs a compiler with `#embed`: clang 19 or later, which every Swift 6.4 toolchain has. While compiling, clang takes about four times the cassette's size in memory: some 1.2 GB for 300 MB.
- Packing is a step of its own until SwiftPM compiles C files that build-tool plugins generate.
- Embedding is tested on macOS; on Windows, `#embed` and the constructor in COFF remain to be confirmed.
