# SwiftDuet — Architecture Summary

This is the short version of [Architecture and Design](ArchitectureDesign.md), for anyone who is going to read or change SwiftDuet's code. The numbers in brackets lead to its sections.

## The idea

An application made with SwiftDuet has two halves. The **backend**, in Swift, has the windows, the state and the logic. The **frontend** is a web page in each window, drawn by the system's web engine: it shows the state, and turns what the user does into requests. Three ideas shape the rest ([2](ArchitectureDesign.md#2-philosophy)):

1. **A window is an object.** Each window is an instance of a subclass of `Window`, which keeps the window's state, says which page it shows, and overrides the events that it needs. The application is an object too, `Desktop.shared`, which runs the event loop and owns the windows.
2. **State lives in Swift.** The page reads it, and asks for changes, but never writes it. So there's only one source of truth, and a page can be loaded again at any time without losing anything.
3. **Few pieces, strictly.** The two halves talk in only three ways. Combine them before you add another:

| Piece | Direction | What it does |
|---|---|---|
| `@Tell` | Swift → page | Publishes a property, which the page can only read. |
| `@Invocable` | page → Swift | Lets the page call a method, the only way to change the state. |
| `@Ask` | Swift ↔ page | Asks the page a question, and waits for the answer. |

This is a vending machine. When a coin goes in, Swift changes `credit`, and the page shows it:

```swift
@Exposed("../Web/VendingMachine.ts") final class VendingMachine: Window {
    override var page: any Page { LocalPage(index: indexURL) }
    @Tell var credit = 0   // in cents
    @Ask func wantsReceipt() async throws(AskError) -> Bool

    @Invocable func buy(_ soda: Soda) throws(PurchaseError) {
        guard printer.hasPaper else { throw .noPaperForReceipt }
        guard credit >= soda.price else { throw .notEnoughMoney }
        credit -= soda.price
        Task { if (try? await wantsReceipt()) == true { printer.print(soda) } }
    }
}
```

```ts
import { VendingMachine } from "./VendingMachine.js"   // written by sd-cli generate
VendingMachine.listen("credit", cents => showCredit(cents))
cola.onclick = () => VendingMachine.buy("cola").catch(showError)
VendingMachine.answer("wantsReceipt", () => askCustomer("Do you want a receipt?"))
```

## How it works

**A window's life.** A new window is only a Swift object. `Desktop.shared.attach(_:)` makes the native window and its webview, both hidden, and loads the page. When the page is ready, `didLoad()` shows the window, so the user never sees a blank one. Before the user closes it, SwiftDuet asks `shouldClose()`; before the application quits, it asks every window, and one `false` cancels. A closed window keeps its state, and can be attached again. ([3.2](ArchitectureDesign.md#32-window-the-lifecycle))

**The page.** `Page` is a protocol: a page answers requests for files, as a web server would. The files can come from a directory (`LocalPage`), a cassette in the executable (`CassettePage`), or anywhere else, with a type of your own. SwiftDuet serves them at an origin of its own, such as `be://be.localhost`, because modules and `fetch()` don't work well from `file://`. Two kinds of page come from another server: `ExternalPage`, for development, and `WebSitePage`, for someone else's site. ([3.3](ArchitectureDesign.md#33-page-what-a-window-shows), [4.1](ArchitectureDesign.md#41-serving-the-frontend))

**The bridge.** A small script, `be.js`, gives the page the `be` object, through which it talks to Swift. The messages are JSON text, and follow one rule: *everything that goes to the page travels over a single channel, in order*. So when the reply to `buy` arrives, the page already has the new `credit`. A page starts by saying `hello`, and Swift answers with all the state: that covers the first load, a reload, and a window attached again. ([4.2](ArchitectureDesign.md#42-the-bridge), [4.3](ArchitectureDesign.md#43-the-runtime-in-the-page))

**Types on both sides.** Macros check the declarations in Swift, and `sd-cli generate` writes them in TypeScript or JavaScript. Both read them with the same code, so they never disagree. ([3.4](ArchitectureDesign.md#34-exposing-a-window-exposed-tell-and-invocable), [3.6](ArchitectureDesign.md#36-typed-frontends-sd-cli-generate))

**Work that takes time.** `@Invocable` methods are synchronous on purpose: `buy` takes or refuses the order at once, before it changes anything. Longer work, such as the receipt, goes on in a `Task`, which changes the state as it progresses. Only `@Ask` waits for the page: for 10 seconds, unless it says otherwise, or until the page changes or the window closes. ([3.4](ArchitectureDesign.md#34-exposing-a-window-exposed-tell-and-invocable), [3.5](ArchitectureDesign.md#35-asking-the-page-ask))

**The system's features.** Dialogs, printing, menus, hotkeys, the clipboard, status items and the user's settings belong to Swift: the page calls a method, which uses them and publishes the result. ([3.1](ArchitectureDesign.md#31-desktop-the-application), [3.2](ArchitectureDesign.md#32-window-the-lifecycle))

## Rules to keep

- **The application's code runs on the main actor**, and nothing may hold it up, such as a dialog with an event loop of its own. On Windows and Linux, the native windows are on another thread, inside the port, which sends its events to the main actor, in order, and never waits for it. ([4.7](ArchitectureDesign.md#47-platforms))
- **Secure by default.** Only the application's own pages can talk to Swift, and only their own scripts run. Those pages never leave the application: links to other sites open in the browser. ([4.4](ArchitectureDesign.md#44-containment))
- **Fail fast.** In a debug build, a mistake in the code stops the application at once, and says what's wrong. In a release build, it goes to the log, and the application goes on in a documented way. An error that `buy` throws isn't a mistake: it rejects the page's `Promise`. ([4.6](ArchitectureDesign.md#46-errors))
- **The core doesn't know the platform.** Only the directories in `Platforms` use AppKit, WebKit, Win32 or GTK, and each port gives the core the same interface. In the API, each platform has settings of its own, `appKit`, `win32` and `gtk`, which presets such as `.tool` set all at once. ([3.2](ArchitectureDesign.md#32-window-the-lifecycle), [4.7](ArchitectureDesign.md#47-platforms))

## Where things are

In `Sources/SwiftDuet`, `Application` has most of the public API, `Bridge` the messages, `Serving` the pages, and `Platforms` the ports: `AppKit` and `AppleWK` for macOS, `Win32` and `WebView2` for Windows, `GTK` and `WebKitGTK` for Linux. Beside it are the macros, `sd-cli`, and three optional modules, `Cassette`, `CassettePacking` and `LoopbackRedirect`. The [appendix](ArchitectureDesign.md#appendix-reference) has the messages and rules, the code the exact interfaces, and [Decisions.md](Decisions.md) the alternatives that were discarded.
