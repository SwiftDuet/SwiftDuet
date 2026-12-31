# sd-cli generate — User Manual

`sd-cli generate` reads the Swift code of your windows and writes, for each one, a TypeScript file, or JavaScript with JSDoc types, through which the page talks to the window with types: its state, its methods and its questions. This manual explains how to mark the windows, how to run the generator, how to use what it writes, and what to do when it reports an error. The reasons behind the design are in [ArchitectureDesign.md](ArchitectureDesign.md), section 3.6.

## 1. What it does

Without the generator, a page talks to its window through the global `be` object, which is untyped: a misspelt name or an argument of the wrong type only fails when the page runs.

```js
be.listen("cuont", count => …)        // never called: there's no "cuont"
await be.invoke("click", { dir: 1 })  // fails in Swift: the argument is "direction", a string
```

With the generator, the Swift declarations become typed code, and the editor and the TypeScript compiler catch those mistakes as you type:

```swift
@Exposed("../Web/Clicker.ts")
final class Clicker: Window {
    @Tell var count = 0
    @Invocable func click(direction: Direction) { … }
    @Ask func canClose() async throws(AskError) -> Bool
}
```

```ts
import { Clicker } from "./Clicker.js"

Clicker.listen("count", count => display.textContent = String(count))
await Clicker.click("up")
Clicker.answer("canClose", () => Clicker.state.count === 0)
```

The generated code is a thin layer over `be`: it adds types, not state or behaviour, and the page can still use `be` directly.

For unit testing, the generator can also emit Swift extensions for `SwiftDuetTesting`'s `TestPage`, exposing each window's state, methods and questions with their Swift types (section 6.5).

## 2. Getting started

### 2.1 Marking a window

Give `@Exposed` the path of the file to write:

```swift
import SwiftDuet

/// The window that edits one document.
@Exposed("../../Web/EditorWindow.ts")
final class EditorWindow: Window {
    /// The document being edited.
    @Tell var document = Document(title: "Untitled", text: "")
    @Tell var wrapping: Wrapping = .word

    /// Replaces the text.
    @Invocable func edit(text: String) { … }

    /// Saves the document under a new title.
    @Invocable func save(as title: String?, overwrite: Bool?) throws -> Bool { … }

    @Invocable(arguments: .object) func find(_ query: String, caseSensitive: Bool?, limit: Int?) -> [Int] { … }

    /// Asks the page for the selected text.
    @Ask func selection() async throws(AskError) -> String?

    @Ask func confirm(title: String, detail: String?) async throws(AskError) -> Bool
}

/// What the editor shows.
struct Document: Codable, Equatable {
    /// The document's title.
    var title: String
    var text: String
    var savedAt: Date?
    var tags: [String] = []
}

/// How the text is wrapped.
enum Wrapping: String, Codable {
    case none
    case word
    case character = "char"
}
```

A class without a path, `@Exposed` alone, still works with the bridge, but the generator writes nothing for it.

### 2.2 Choosing how to run it

| Way | Command | Language | Where the files go | Suits |
|---|---|---|---|---|
| Command line | `swift run sd-cli generate Sources` | TypeScript or JavaScript | Where each path says | A frontend with its own build, such as Vite; scripts |
| Command plugin | `swift package --allow-writing-to-package-directory sd-cli generate` | TypeScript or JavaScript | Where each path says, inside the package | The same, without remembering the inputs |
| Build-tool plugin | Added to the target in `Package.swift` | JavaScript only | The root of the target's resource bundle | Plain JavaScript pages bundled with the application, regenerated on every build |

With the command line or the command plugin, the generated files live in the source tree: commit them with the frontend, and run the generator again after changing a window, or keep it running with `--watch` (section 6.4). With the build-tool plugin, they never appear in the source tree.

### 2.3 Your first run

From the package's directory:

```bash
swift run sd-cli generate Sources
```

```text
Wrote Web/EditorWindow.ts
```

Each file written is printed. A file whose contents haven't changed isn't written again, and isn't printed, so tools that watch the frontend's files don't reload for nothing.

## 3. The `@Exposed` path

### 3.1 Where the file goes

| Path | File written |
|---|---|
| `"../Web/Main.ts"` | Relative to the directory of the Swift file that declares the class, after resolving its symbolic links. |
| `"/Main.ts"` | Relative to the *emit root*: the current directory, or the one given with `-r`. The command plugin uses the package's directory. |
| `"Main"` | A missing extension is added: `Main.ts` or `Main.js`. |
| `"Main.ts"` with `-e js` | The extension is replaced with the language's: `Main.js`. |

Directories that don't exist are created. The path must be a string literal without interpolation, and must name a file: `""` and `"Web/"` are errors. Write it with `/` between its components, on Windows too, so that the same code generates the same files on every platform.

A path that starts with `/` doesn't change when the Swift file moves, which suits a package whose frontend sits in one place:

```swift
@Exposed("/Frontend/src/windows/EditorWindow.ts")
```

Run from the package's directory, which is the emit root unless `-r` gives another, this writes `Frontend/src/windows/EditorWindow.ts` there.

The generator never deletes a file. After changing a path, or removing a window, delete the old file yourself.

### 3.2 Several windows in one file

Classes whose paths name the same file share it. The types they use are written once, and the page imports each window by name:

```swift
@Exposed("/Web/Windows.ts") final class EditorWindow: Window { … }
@Exposed("/Web/Windows.ts") final class PreferencesWindow: Window { … }
```

```ts
import { EditorWindow, PreferencesWindow } from "./Windows.js"
```

### 3.3 Inheritance

A window's generated code includes the state, methods and questions it inherits from every `@Exposed` class above it. A base class needs no path of its own, but its file must be among the inputs, along with the file of every class between the window and `Window`:

```swift
@Exposed
class DocumentWindow: Window {
    @Tell var isDirty = false
    @Invocable func revert() { … }
}

@Exposed("../Web/EditorWindow.ts")
final class EditorWindow: DocumentWindow {
    @Tell var text = ""
}
```

`EditorWindow.state` has `isDirty` and `text`, and `EditorWindow.revert()` exists. A JavaScript name used both by a class and by one of its superclasses is an error.

## 4. Using the generated code

Each window becomes one frozen object named after its class. What it holds depends on what the window declares:

| Member | When | What it does |
|---|---|---|
| `ready` | Always | A `Promise` resolved when the page has received the window's state. |
| `state` | The window has `@Tell` properties | The current state, read-only. |
| `listen(name, callback)` | The window has `@Tell` properties | Calls `callback` with the value of `name` right away, if there is one, and on every change. Returns a function that stops listening. |
| `answer(name, handler)` | The window has `@Ask` methods | Registers the handler that answers the question `name`. Returns a function that removes it. A question has at most one handler at a time. |
| A method per `@Invocable` | The window has `@Invocable` methods | Calls the Swift method and returns a `Promise` of its result. |

The file also exports the types the page may need in its own code:

| Type | Contents |
|---|---|
| `EditorWindowState` | The state: one `readonly` property per `@Tell`. |
| `EditorWindowAnswers` | The type of each question's handler. |
| `Document`, `Wrapping`… | An interface or a union for each structure or enum the window uses (section 5). |

### 4.1 Reading the state

```ts
import { EditorWindow } from "./EditorWindow.js"

await EditorWindow.ready
title.textContent = EditorWindow.state.document.title

const stop = EditorWindow.listen("document", document => {
    title.textContent = document.title
})
```

The name given to `listen` must be one of the state's, and the callback receives that property's type. `listen` and `state` together are the shape that React's `useSyncExternalStore`, and the stores of other frameworks, expect:

```ts
const doc = useSyncExternalStore(
    callback => EditorWindow.listen("document", callback),
    () => EditorWindow.state.document
)
```

### 4.2 Calling methods

Each `@Invocable` method returns a `Promise`. It resolves with the method's result, or with nothing when the method returns nothing. When the Swift method throws, it is rejected with a `be.BeError`, whose `type` is the name of the Swift error's type and whose `message` is its description:

```ts
await EditorWindow.edit(textArea.value)

try {
    const saved = await EditorWindow.save("Notes")
}
catch (error) {
    console.error(error)
}

const lines = await EditorWindow.find({ query: "TODO", limit: 10 })
```

How the arguments are passed, one by one or in an object, is described in section 4.4.

### 4.3 Answering questions

Each `@Ask` method is a question that Swift asks the page. The page registers one handler per question; the handler returns the answer, or a `Promise` of it:

```ts
EditorWindow.answer("selection", () => window.getSelection()?.toString())

EditorWindow.answer("confirm", async (title, detail) => {
    return await showDialog(title, detail ?? "")
})
```

A question without a handler, or whose handler throws, makes the Swift method throw an `AskError`. The time limits and the other failures are in [ArchitectureDesign.md](ArchitectureDesign.md), A.11.

### 4.4 Arguments

An argument is named after the Swift parameter's label, or after its internal name when the label is `_`: in `save(as title:)` it is `as`, and in `find(_ query:)` it is `query`.

By default, arguments are *positional*: the generated method, or the handler, takes one parameter per Swift parameter, in order. With `arguments: .object` in `@Invocable` or `@Ask`, it takes a single object whose keys are the arguments' names instead, which keeps the names at the call site when there are many. The messages between the page and Swift are the same either way.

| Swift | Generated |
|---|---|
| `@Invocable func edit(text: String)` | `edit(text: string): Promise<void>` |
| `@Invocable func save(as title: String?, overwrite: Bool?) throws -> Bool` | `save(as?: string \| null, overwrite?: boolean \| null): Promise<boolean>` |
| `@Invocable(arguments: .object) func find(_ query: String, caseSensitive: Bool?, limit: Int?) -> [Int]` | `find(args: { readonly query: string; readonly caseSensitive?: boolean \| null; readonly limit?: number \| null }): Promise<readonly number[]>` |
| `@Ask func confirm(title: String, detail: String?) async throws(AskError) -> Bool` | handler `(title: string, detail?: string) => boolean \| Promise<boolean>` |
| `@Ask func selection() async throws(AskError) -> String?` | handler `() => string \| null \| undefined \| Promise<string \| null \| undefined>` |

Optional parameters follow how JSON carries `nil` in each direction:

- **Methods.** Swift accepts either `null` or nothing for an optional argument, so its type includes `null`. Optional parameters at the end of the list can be left out; one followed by a required parameter must be given, if only as `undefined`. With `.object`, optional keys can be left out, and when every key is optional the object itself can be.
- **Questions.** Swift leaves a `nil` argument out, so the handler receives `undefined`, never `null`. An optional answer can be `null` or `undefined`.

A parameter named after a JavaScript reserved word, such as `default`, or named `arguments` or `eval`, gets `_` at the end of its JavaScript name, `default_`. The key in the message keeps the Swift name.

### 4.5 TypeScript or JavaScript

The two languages have the same contents: `-e ts`, the default, writes TypeScript; `-e js` writes an ES module whose types are in JSDoc comments, which editors such as Visual Studio Code read, and which `tsc --checkJs` can check.

| | TypeScript | JavaScript |
|---|---|---|
| Use | Compiled by the frontend's own build (Vite, `tsc`, esbuild…) | Loaded as it is, with `<script type="module">` |
| Import | `import { EditorWindow } from "./EditorWindow.js"`, the extension the compiled file will have | `import { EditorWindow } from "./EditorWindow.js"` |
| The runtime | A local declaration of `be`; nothing global is declared | `be` is read from `globalThis` each time it is used, so the module can be imported where there is none, such as in unit tests |

A page with no build of its own is plain HTML and JavaScript:

```html
<script type="module" src="editor.js"></script>
```

```js
// editor.js
import { EditorWindow } from "./EditorWindow.js"

document.getElementById("save").onclick = () => EditorWindow.save(null, true)
```

### 4.6 Documentation comments

The documentation comments (`///` or `/** … */`) of the windows, their `@Tell` properties, `@Invocable` and `@Ask` methods, and of the structures, enums and properties they use, are copied into the generated code, where the editor shows them on hover and in completion. A comment separated from its declaration by a blank line, or by an ordinary `//` comment, isn't copied.

## 5. Types

### 5.1 How Swift types become TypeScript

| Swift | TypeScript |
|---|---|
| `String`, `Character`, `Substring`, `Date`, `URL`, `UUID`, `Data` | `string` |
| `Int`, `Int8`…`Int64`, `UInt`…`UInt64`, `Float`, `Double`, `CGFloat`, `Decimal` | `number` |
| `Bool` | `boolean` |
| `T?` | `T \| null`; a property of a structure becomes optional instead, `key?: T` |
| `[T]`, `Set<T>`, `ContiguousArray<T>`, `ArraySlice<T>` | `readonly T[]` |
| `[String: T]`, `[Int: T]` | `{ readonly [key: string]: T }` |
| An `enum` with a `String` or `Character` raw value | The union of its raw values, `"none" \| "word" \| "char"` |
| An `enum` with an integer raw value | The union of its raw values, `0 \| 1 \| 2` |
| An `enum` with associated values and synthesized `Codable` | A union of objects, one for each case (section 5.3) |
| A `struct` or `class` with synthesized `Codable` | An interface with its stored properties |
| A `typealias` | The type it stands for |
| A nested type, `Outer.Inner` | `OuterInner` |

Standard types may be written with their module, such as `Foundation.Date` or `Swift.Int`. `Date` is a string in ISO 8601, and `Data` a Base64 string, as `JSONEncoder` writes them; `Decimal` loses precision in JavaScript, so exact values such as money are better as integers in cents, or as strings.

A JavaScript `number` holds every integer only up to ±9007199254740991 (2^53 − 1), and may change a larger one into a different integer on its way to the page or back. Declare large numbers, such as 64-bit identifiers, as `String`, and convert them in Swift:

```swift
struct Sale: Codable, Equatable {
    let id: String   // String(identifier), where identifier is an Int64
}

@Invocable func refund(id: String) throws {
    guard let identifier = Int64(id) else { throw SaleError.notFound }
    …
}
```

In debug builds, an integer beyond that limit that goes to the page or comes from it is a programming error. Release builds don't look for one.

For the `Document` structure and the `Wrapping` enum of section 2.1, the generated file has:

```ts
/** What the editor shows. */
export interface Document {
  /** The document's title. */
  readonly title: string
  readonly text: string
  readonly savedAt?: string
  readonly tags: readonly string[]
}

/** How the text is wrapped. */
export type Wrapping = "none" | "word" | "char"
```

### 5.2 Structures and classes

The interface follows what `JSONEncoder` writes:

- Every stored property is included, `let` or `var`, with or without `willSet` and `didSet`. Computed and `static` properties aren't. `lazy` properties are an error.
- With a `CodingKeys` enum, only the properties it lists are included, under the keys it gives them.
- An optional property is optional in the interface, `savedAt?: string`, because `JSONEncoder` leaves `nil` out rather than writing `null`.
- Generic structures keep their parameters: `struct Page<Item: Codable>` becomes `interface Page<Item>`, and a property of type `Page<Document>` has the type `Page<Document>`.
- A property without a type annotation needs a literal or an initializer call as its initial value (section 5.5).

A type with its own `encode(to:)` or `init(from:)`, in its declaration or in an extension, is an error: the generator can't know what JSON it writes.

### 5.3 Enums with associated values

An enum whose cases have associated values becomes a union of objects, one for each case, as the `Codable` conformance that Swift synthesizes writes them: the object's only key is the case's name, and its value is an object with the case's associated values, under their labels.

```swift
enum Soda: String, Codable { case cola, lemon }

/// What the vending machine is doing.
enum Dispenser: Codable {
    /// Waiting for a coin.
    case ready
    case dispensing(Soda)
    case jammed(reason: String, code: Int?)
}

@Exposed("../Web/VendingMachine.ts") final class VendingMachine: Window {
    @Tell var dispenser: Dispenser = .ready
}
```

Beside `Soda` and the window, the generated file has:

```ts
/** What the vending machine is doing. */
export type Dispenser =
  | {
      /** Waiting for a coin. */
      readonly ready: { readonly [key: string]: never }
    }
  | { readonly dispensing: { readonly _0: Soda } }
  | { readonly jammed: { readonly reason: string; readonly code?: number } }
```

The page tells the cases apart with `in`, which narrows the type; after the last case, it is `never`:

```ts
VendingMachine.listen("dispenser", dispenser => {
  if ("ready" in dispenser) showReady()
  else if ("dispensing" in dispenser) showDispensing(dispenser.dispensing._0)
  else showJam(dispenser.jammed.reason)
})
```

The objects follow what `JSONEncoder` writes:

- A value without a label is under `_0`, `_1`… by its position among the case's values: in `case mixed(Int, x: String, Bool)`, the keys are `_0`, `x` and `_2`. A label, as in `case dispensing(soda: Soda)`, makes the page's code clearer: `dispenser.dispensing.soda`.
- A case without associated values has an empty object.
- An optional value is optional in the object, `code?: number`, because `JSONEncoder` leaves `nil` out. Every other value is included, even one with a default value.
- With a `CodingKeys` enum, only the cases it lists are included, under the keys it gives them, because `JSONEncoder` can't encode the others. A case's own coding keys, named after it with its first letter in upper case, such as `JammedCodingKeys` for `jammed`, choose and rename its values in the same way.
- Generic enums keep their parameters, as structures do, and `indirect` enums can refer to themselves.

An object with the keys of two cases isn't a value of the enum: `JSONDecoder` refuses it, so passing it to an `@Invocable` method, or answering a question with it, is a programming error. In JavaScript, the union is a JSDoc `@typedef`, without the cases' documentation, which JSDoc has nowhere to put. An enum whose cases have no associated values still needs a raw value, which makes it a union of strings or numbers.

### 5.4 Where the types come from

The generator reads syntax, not compiled modules, so it knows only the types declared in the files it reads. A window's types, its superclasses, and the types those refer to must all be among the inputs. Types from other modules, frameworks included, can't be followed; declare a `Codable` structure of your own for the data the page needs.

The types a window uses are written in each generated file that needs them. TypeScript compares types by their structure, so the copies in two files are interchangeable.

### 5.5 `@Tell` properties without a type annotation

The type of a `@Tell` property, or of a structure's property, without an annotation comes from its initial value, when that is:

| Initial value | Type |
|---|---|
| A number literal, such as `0`, `-1` or `2.5` | `number` |
| A string literal | `string` |
| `true` or `false` | `boolean` |
| A non-empty array or dictionary literal whose elements all have the same one of these types | `readonly T[]` or `{ readonly [key: string]: T }` |
| An initializer call, such as `Document()`, `Document.init(title: "")` or `[Document]()` | The type it creates |

Anything else, such as `.word`, `[]`, a function call or a property of another object, needs an annotation: `@Tell var wrapping: Wrapping = .word`.

### 5.6 What can't be used

These are reported as errors:

- Types not declared in the files read, and names declared more than once in them.
- Protocols, `any` and `some` types, `Any`, `AnyObject`, `Void` and `Never`.
- Tuples and function types.
- Enums with neither a raw value nor associated values, and raw values that aren't plain literals.
- Dictionaries whose keys aren't `String` or `Int`, which `JSONEncoder` writes as arrays of keys and values: even `Int64`, `UInt8` and the other integer types.
- Types with their own `encode(to:)` or `init(from:)`, `lazy` properties, and generic type aliases.
- Two types whose generated names would be the same, such as `A.Item` and a top-level `AItem`; a type that would be called `Promise`; and a window whose generated names, such as `EditorWindowState`, clash with a type or another window in the same file.

## 6. Running it

### 6.1 The command line

```text
sd-cli generate <inputs>... [-e|--emit ts|js|swift] [-r|--emit-root <directory>] [-o|--output-directory <directory>] [--module <name>] [--testable] [-w|--watch] [--color auto|always|never] [-q|--quiet] [--json]
```

| Option | Meaning |
|---|---|
| `<inputs>` | Swift files and directories, at least one. A directory is read recursively, following symbolic links; only `.swift` files are read, and entries whose names start with `.`, such as `.build` and `.git`, are skipped. Each real file is read once, however many paths lead to it. |
| `-e`, `--emit` | `ts` for TypeScript (the default), `js` for an ES module with JSDoc types, or `swift` for `SwiftDuetTesting` `TestPage` extensions (section 6.5). |
| `-r`, `--emit-root` | The directory that paths starting with `/` are relative to. The default is the current directory. |
| `-o`, `--output-directory` | Writes every generated file directly into this directory using only its file name. With `--emit swift`, sets the directory for `<module>TestPages.swift` (defaults to the current directory). |
| `--module` | Required with `--emit swift`: the Swift module declaring the windows; also sets the output file name (`<module>TestPages.swift`). |
| `--testable` | With `--emit swift`: emits `@testable import <module>` so a test target can access `internal` windows and types. |
| `-w`, `--watch` | Keeps running, and generates the files again whenever the inputs change (section 6.4). |
| `--color` | `auto` (the default), `always` or `never`: controls ANSI colours. In `auto` mode, colours are enabled on terminals unless `NO_COLOR`, `CLICOLOR=0` or `TERM=dumb` is set, and forced by `CLICOLOR_FORCE`. |
| `-q`, `--quiet` | Suppresses progress lines while still reporting errors. |
| `--json` | Writes machine-readable JSON to standard output (newline-delimited JSON events with `--watch`). |
| `-h`, `--help` | Shows the options. |

On Windows, the paths given to the command can be written with `\` or `/`.

From the package's directory, `swift run sd-cli generate` builds and runs it. Without `--watch`, it exits with status 0 when it has written the files, or there was nothing to write, and 1 when it found errors.

### 6.2 The command plugin

The command plugin runs the generator over the targets of your package, so you don't have to give the inputs. In a package that depends on SwiftDuet:

```bash
swift package --allow-writing-to-package-directory sd-cli generate
```

```text
swift package --allow-writing-to-package-directory sd-cli generate [--target <name>]... [-e ts|js] [-r <directory>] [-w]
```

- Without `--target`, it reads every target except the tests. `--target` can be repeated.
- The emit root is the package's directory, so `@Exposed("/Web/Main.ts")` writes `Web/Main.ts` at the root of the package, unless `-r` gives another directory.
- The other options go to `sd-cli generate` as they are.
- `--allow-writing-to-package-directory` gives the plugin the permission it needs to write the files. On macOS, SwiftPM's sandbox lets it write only inside the package's directory, so every path must lead there.

The [Clicker sample](SampleApps.md) uses it to regenerate its JavaScript modules, from its directory:

```bash
swift package --allow-writing-to-package-directory sd-cli generate -e js
```

### 6.3 The build-tool plugin

The build-tool plugin generates JavaScript on every build in which the target's Swift files changed, and adds the files to the target's resources. Add it to the target that declares the windows:

```swift
dependencies: [
    .package(url: "https://github.com/SwiftDuet/SwiftDuet.git", from: "1.8.0"),
],
targets: [
    .executableTarget(
        name: "Editor",
        dependencies: [
            .product(name: "SwiftDuet", package: "SwiftDuet"),
        ],
        resources: [.process("Web")],
        plugins: [
            .plugin(name: "SwiftDuetGenPlugin", package: "SwiftDuet"),
        ]
    ),
]
```

A build command can only write inside the plugin's own work directory, and SwiftPM puts the files a plugin generates at the root of the target's resource bundle. So, with the build-tool plugin:

- The language is always JavaScript, whatever the path's extension.
- Only the file name of each path counts: `@Exposed("Web/EditorWindow.js")` and `@Exposed("EditorWindow.js")` both give `EditorWindow.js` at the root of the bundle. Paths with the same file name share a file.
- The pages that import the generated modules must be at the root of the bundle too. `.process("Web")` puts the files of `Web` there; `.copy("Web")` would keep them in a `Web` directory, where `./EditorWindow.js` wouldn't be found.
- The page is then found at the root: `Bundle.module.url(forResource: "editor", withExtension: "html")`.
- It reads only the target's own Swift files, so a window's superclasses and types must be declared in the same target.

The plugin has to declare the files it will write before the generator runs, so it finds the `@Exposed` paths with a scanner of its own. Write each path as a plain string literal on one line, without escapes, so that the scanner reads it; if the scanner and the generator disagree, the build stops with an error that says so.

To generate TypeScript, or to write the files where their paths say, use the command line or the command plugin instead.

### 6.4 Watching for changes

With `--watch`, from the command line or the command plugin, the generator writes the files and then keeps running, generating them again whenever a Swift file, a directory or a symbolic link among its inputs is created, changed, removed or renamed:

```bash
swift run sd-cli generate Sources -w
```

```text
Watching Sources for changes. Press Ctrl+C to stop.
[14:03:12] Wrote Web/EditorWindow.ts
[14:05:40] Up to date
[14:06:02] /Projects/Editor/Sources/Editor/EditorWindow.swift:12:20: error: can't find the type 'Foo' in the files read; add the file or directory that declares it
```

- It waits for a burst of changes to settle, such as an editor saving several files, and then generates once.
- Each line starts with the time. `Up to date` means that the changes didn't change any generated file.
- Errors don't stop it, and don't touch the files it wrote before: fix the Swift code, save, and it generates again.
- The files it writes, and any file that isn't Swift, don't wake it, so it can share a directory with the frontend.
- A file or directory added under a watched directory is watched from then on.
- It stops with Ctrl+C or, except on Windows, `SIGTERM`, or when the process that started it ends, and then exits with status 0, so that tools that run it alongside a development server don't take it for a failure. It exits with status 1 only if an input doesn't exist when it starts.
- On macOS it learns about changes from FSEvents, and on Linux from inotify. Where they're unavailable, such as in the sandbox of the command plugin on macOS, when Linux's watches run out (`fs.inotify.max_user_watches`), or on Windows, it compares the files' modification dates twice a second.

It can run next to the frontend's development server, for example in a second terminal while Vite serves the page:

```bash
swift run sd-cli generate Sources -w
```

```bash
npx vite
```

### 6.5 Generating `TestPage` members for tests

`SwiftDuetTesting`'s `TestPage` simulates a web page so you can test `@Exposed` windows headlessly with `swift test` ([ArchitectureDesign.md](ArchitectureDesign.md), section 3.7). Its typed members use each window's Swift names, labels and types:

```swift
let page = try TestPage(for: EditorWindow())
try page.invoke.open(path: "notes.txt")
#expect(try page.state.title == "notes.txt")
```

To generate these members automatically, add `SwiftDuetTesting` and the `SwiftDuetTestPagePlugin` build-tool plugin to your test target:

```swift
.testTarget(
    name: "EditorTests",
    dependencies: [
        "Editor",
        .product(name: "SwiftDuetTesting", package: "SwiftDuet"),
    ],
    plugins: [
        .plugin(name: "SwiftDuetTestPagePlugin", package: "SwiftDuet"),
    ]
)
```

How `--emit swift` works:

- **Scanned targets:** `SwiftDuetTestPagePlugin` scans the test target's own Swift files and those of every local package target it depends on. For each target that mentions `@Exposed`, it generates `<module>TestPages.swift` and compiles it into the test target. Dependent modules are imported with `@testable import`, so `internal` windows and types remain accessible in debug test builds.
- **Included windows:** Every `@Exposed` window is included—with or without an explicit output path—unless it (or an enclosing type) is `private`, `fileprivate` or generic.
- **Generated namespaces:** For each window, `TestPage.State` and `TestPage.History` receive its `@Tell` properties, `TestPage.Invocations` receives its `@Invocable` methods, and `TestPage.Answers` and `TestPage.Questions` receive its `@Ask` questions. Members keep their Swift names (for example, `@Tell("total") var sum` becomes `page.state.sum`). Because each extension is constrained to the window class (`extension TestPage.State where W: EditorWindow`), subclasses inherit their superclasses' generated members automatically.
- **Type spelling:** Types nested in a window, superclass or other scanned type are qualified with their enclosing types (such as `EditorWindow.Mode`). Types declared outside the scanned files (such as `Date` or types from other modules) are written as declared alongside the window file's imports. Unlike TypeScript emission, `--emit swift` does not require types to be JavaScript-representable at generation time; `TestPage` reports a `TestPageError` at runtime if a test reads or writes a non-`Codable` value.
- **Type inference:** A `@Tell` property without an explicit type annotation uses the same literal inference rules as section 5.5, mapped to Swift types: `Int`, `Double`, `String`, `Bool`, `[T]`, `[String: T]`, `[Int: T]`, or the type constructed by an initialiser call.
- **Access control:** Referencing a `private` or `fileprivate` type in an exposed member fails generation with an error because the test target cannot name it.

You can also invoke this mode directly from the command line:

```bash
swift run sd-cli generate --emit swift --module Editor --testable -o Generated Sources/Editor
```

This writes `Generated/EditorTestPages.swift` and also supports `--watch`.

## 7. Errors

The generator is strict, as the macros are: rather than write types that might be wrong, it stops. Errors are printed to standard error in the form compilers use, with the file's full path, so terminals and editors link them to the place:

```text
/Projects/Editor/Sources/Editor/EditorWindow.swift:12:20: error: can't find the type 'Foo' in the files read; add the file or directory that declares it
```

When there is any error, no file is written, not even those of the windows without errors, and the command exits with status 1. The macros check the same rules for each declaration when the package is compiled, with the same code, so most mistakes in `@Exposed`, `@Tell`, `@Invocable` and `@Ask` appear in the compiler first.

| Error | What to do |
|---|---|
| `no such file or directory` | An input doesn't exist; check the path, which is relative to the current directory. |
| `the superclass '…' of '…' isn't in the files read` | Add the file or directory that declares the superclass to the inputs. |
| `can't find the type '…' in the files read` | Add the file that declares the type, or, for a type from another module, declare a structure of your own (section 5.4). |
| `'…' is ambiguous: it's declared in … and …` | Two files declare a type with the same name; rename one, or read fewer files. |
| `the type '…' can't be used from JavaScript` | Use a `Codable` structure, an enum with a raw value or with associated values, or a standard type (section 5.1). |
| `sd-cli generate can't infer the type of …; give it a type annotation` | Add a type annotation to the property (section 5.5). |
| `'…' is private, so the TestPage members of '…' can't use it; make it internal` | With `--emit swift`: raise the type's visibility to `internal` so the test target can access it via `@testable import` (section 6.5). |
| `--emit swift needs --module` | Pass `--module <name>` with the module that declares the windows (`SwiftDuetTestPagePlugin` passes it automatically). |
| `the enum '…' needs a String or integer raw value` | Give the enum a raw value, or use a structure. |
| `'…' has its own encode(to:)` or `init(from:)` | The generator can't know the JSON such a type writes; use another type for what the page sees. |
| `dictionaries used from JavaScript need String or Int keys` | Change the key type, or use an array of structures. |
| `the JavaScript name '…' of this … is already used by …` | A superclass uses the name already; give one of them another name, such as `@Invocable("saveAs")`. |
| `the types '…' and '…' would both be called '…' in the generated code` | Rename one of the types. |
| `the generated '…' of '…' has the same name as …` | Two windows, or a window and a type, written to the same file would get the same name; give them different paths, or rename one. |
| `'…' was generated, but the build-tool plugin didn't find the @Exposed path that names it`, or `the build-tool plugin found an @Exposed path for '…', but no file of that name was generated` | Build-tool plugin only: write the path as a plain string literal on one line (section 6.3). |
