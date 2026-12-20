# SwiftDuet — Architecture and Design

SwiftDuet is a Swift framework for desktop applications whose interface is made with web technologies (HTML, CSS and JavaScript) and shown in the operating system's own webview. The name evokes the HTML `<div>` element.

This document is for people who work on SwiftDuet. It explains the ideas behind the design, the pieces that follow from them, and how those pieces work inside. The exact interfaces, message formats and rules are gathered in the [appendix](#appendix-reference). The alternatives that were discarded, and the questions that are still open, are in [Decisions.md](Decisions.md). How to *use* SwiftDuet is told by the documentation in the code.

## 1. The idea

A desktop application made with SwiftDuet has two halves. The **backend** is Swift: it owns the windows, the application's lifecycle, the state and the logic. The **frontend** is a web page: it presents the state and turns the user's gestures into requests. Each window shows one page, served by SwiftDuet and displayed in the system's webview: WebKit on macOS, WebKitGTK on Linux and WebView2 on Windows.

The idea is close to Tauri's. What sets SwiftDuet apart is the backend's language and, above all, its shape: an object-oriented API in which each window is an object you subclass, and a deliberately small set of ways for the two halves to talk.

## 2. Philosophy

Three ideas shape everything else.

### 2.1 A window is an object

A visual interface is made of things with identity: this window, with this page, at this size, with this state. SwiftDuet models them as objects. Each window is an instance of a subclass of `Window`, which is the *controller* in the Model-View-Controller sense: the *view* is the web page, and the *model* is the state the subclass keeps in Swift.

```swift
@Exposed final class Clicker: Window {
    @Tell var count = 0

    override var page: any Page {
        LocalPage(index: indexURL)
    }

    init() {
        super.init(title: "Clicker")
    }

    @Invocable func click(direction: Direction) {
        count += direction == .up ? 1 : -1
    }

    override func shouldClose() async -> Bool {
        count == 0
    }
}
```

The library "fills in the blanks" through what the subclass overrides: the `page` it shows, `didLoad()`, `didResize(to:)`, `shouldClose()` and the other `did…` and `should…` events. Behaviour is specialised by inheritance, and the compiler checks every `override`. That is why `Window` is a class and not a protocol: a window has to hold native state, and in a protocol a misspelt method would compile silently, never to be called.

The application as a whole is an object too, but there is only one: `Desktop.shared`, the application's "graphical desktop". It runs the event loop and keeps each attached window alive until the window closes. Application-wide events (launch, termination, reopening) go to its *delegate*; each window's own events go straight to that window.

### 2.2 State lives in Swift

The frontend presents; it does not own. The state the interface shows lives in Swift, and it flows to the page in one direction only. The page reads it, asks for changes, and, when Swift needs something only the page knows, answers questions. It never writes the state itself.

This has consequences that run through the whole design:

- **There is one source of truth.** Swift never has to reconcile two copies of the state, so there are no simultaneous writes and no echoes.
- **A page can come and go.** Whenever a page starts, after the first load, a reload or a re-attach, it receives all the current state at once. The page keeps nothing that would be lost.
- **The frontend can be anything.** Plain HTML, React or anything else works, because SwiftDuet only asks the page to read state, call methods and answer questions.

When something changes in the frontend that Swift needs to know, such as a video starting to play, the frontend reports it by invoking a method as it happens, and Swift keeps it as state. Asking the page is kept for the answers that exist only in the frontend at the moment they are needed, such as the user's choice in a confirmation dialog.

### 2.3 Few pieces, strictly

The two halves talk through exactly three mechanisms:

| Direction | Piece | Purpose |
|---|---|---|
| Swift → page | `@Tell` | Publishes state, which the page can only read. |
| Page → Swift | `@Invocable` | Lets the page invoke a method: the only way for the frontend to change state. |
| Swift ↔ page | `@Ask` | Swift asks a question, and the page answers. |

```text
  Swift (Window)                           JavaScript (page)
 ┌───────────────┐   @Tell: state         ┌────────────────┐
 │  properties   │ ─────────────────────▶ │  be.state      │
 │  methods      │ ◀───────────────────── │  be.invoke()   │
 │               │   @Invocable: actions  │                │
 │  @Ask methods │ ◀────────────────────▶ │  be.answer()   │
 └───────────────┘   @Ask: questions      └────────────────┘
```

Everything else is built from these. A stream of values is an invocation that starts it plus a `@Tell` that carries each value. A one-off notice is a `@Tell` that is set and then cleared. Data shared between windows is a plain Swift variable that updates each window's `@Tell`. Each new mechanism would be one more thing to learn, to port and to keep consistent, so SwiftDuet prefers to show how to combine the three.

Because there are few pieces, they can afford to be **strict**. Types are checked when messages are decoded: a number is never a Boolean, a missing argument is never silently `nil`. The macros check what they can at compile time: valid JavaScript names, no repeated names, no unsupported method shapes. And programming errors **fail fast**: in debug builds, they stop the application immediately with a detailed message; in release builds, they are written to the log and the application carries on in a defined way. It is better to fail early and visibly than to carry on in an inconsistent state.

### 2.4 Ground rules

Two further rules are not ideas so much as conditions that the design accepts from the start:

- **The application's code runs on the main thread.** AppKit requires it. In Swift, this is expressed with `@MainActor`: `Window` and `Desktop` are isolated to the main actor, which also makes them safe to pass between tasks. On Windows and Linux, the native windows are on a thread of their own, which no one sees outside the port (section 4.7).
- **Secure by default.** Only pages from a trusted origin can talk to the backend, the webview never leaves the application, and only scripts the application serves itself run (section 4.4).

## 3. The pieces

### 3.1 `Desktop`: the application

`Desktop` is a singleton because a process has a single event loop. It starts that loop with `run()`, owns the attached windows and status items, and shows the application's menu bar, which its delegate gives (section 3.2).

`Desktop` is `final`, so the application customises it through its `DesktopDelegate`, which it holds with a **strong** reference: `Desktop.shared.delegate = AppDelegate()` would otherwise be released at once. Every delegate method has a default, and every one is declared in the body of the protocol, so the application's implementation is always the one called.

Termination follows one order, whatever starts it (⌘Q, the Dock, `terminate()`, the last window closing, or, on Linux, `SIGTERM`, as when the session ends): each attached window is asked `shouldClose()`, and then the delegate is asked `shouldTerminate()`. A single `false` cancels. A window that protects unsaved changes therefore protects them in the same way whether the user closes it or quits the application. The last window is the last that isn't a tool window: palettes don't keep an application running, and close with it.

**URLs and instances.** The files and URLs that the system asks the application to open reach the delegate's `open(urls:)`: on macOS through AppKit, from the associations of `Info.plist`; on Windows and Linux from the command line, which `LaunchArguments` reads in `run()`, before `didFinishLaunching()`. The application's own URL schemes, such as `myapp` for the address to which a login in the browser returns, are `Desktop.shared.urlSchemes`, and its identifier is `Desktop.shared.applicationID`; both come usually from `AppIdentity`, which `sd-cli bundle` writes from the profile's `AppID` and `URLSchemes`. macOS learns the schemes from the bundle's `CFBundleURLTypes`, and Linux from the `.desktop` file's `MimeType`, `x-scheme-handler/<scheme>`, both written by `sd-cli bundle`; Windows has no such file, so `run()` registers each scheme under `HKEY_CURRENT_USER\Software\Classes`, with the running executable and `"%1"` as the command, again whenever the executable has moved. On macOS, a URL opened while the application runs reaches it there; on Windows and Linux, the system launches the executable again. With the delegate's `isSingleInstance`, which also needs `applicationID`, the instance launched later gives the first one what it was launched to open, which receives it in `open(urls:)`, or, without anything to open, in `shouldReopen(hasVisibleWindows:)`, whose usual reopening activates its first visible window; then the later one exits in `run()`, before `didFinishLaunching()`. On Windows, the first instance holds a mutex of the session's, `Local\<applicationID>.SwiftDuet`, and receives `WM_COPYDATA`, a JSON array of URLs, in a window of the windows' thread that only receives messages, titled with the identifier; the later one finds it with `FindWindowEx`, waiting a few seconds while the first is starting, and calls `AllowSetForegroundWindow` for it before sending. On Linux, the first instance exports `/org/swiftduet/Instance`, with the method `Open(as uris, s activationToken)`, on the session's D-Bus, and owns the identifier as a bus name, asked for with `DO_NOT_QUEUE`; the later one calls `Open` with the URIs and the token of activation it was launched with, `XDG_ACTIVATION_TOKEN` or `DESKTOP_STARTUP_ID`, read before GTK takes it, and the next window activated presents itself with that token, which lets it take the focus on Wayland. If the instances can't meet, as without a session bus, each runs on its own, with a warning. The instance that receives isn't activated by itself: the delegate activates the window that shows what was opened.

**Opening URLs and logging in.** `openExternally(_:)` sends a URL the other way, to the application that the user chose for it: an `http` or `https` URL to the browser, through `NSWorkspace` on macOS, `ShellExecuteW` on Windows and GTK's `GtkUriLauncher` on Linux, the same calls with which a page's link to another origin is opened (section 4.4). It's how an application starts a login in the system's browser, as RFC 8252 asks. The browser comes back either through a URL of the application's own scheme, as above, or through a redirect to the loopback address, `http://127.0.0.1:<port>/`, which is the only one that some providers, Google among them, accept from a desktop application. The optional `LoopbackRedirect` module, which doesn't depend on SwiftDuet, receives that one: a `LoopbackRedirectListener` listens on 127.0.0.1, at a port that the system chooses, gives the provider its `redirectURI`, and, with `waitForRedirect(respondingWith:timeout:)`, waits for the browser's `GET` of it, which it answers with a page of the application's and returns. A listener receives one redirect: it's a noncopyable value, which the wait uses up, so its socket closes when the wait ends, however it ends, and the compiler refuses a second wait; one that is never waited for closes at the end of its scope. It's a minimal HTTP server of its own, over BSD sockets on macOS and Linux and Winsock on Windows; it never blocks a thread, since it checks its socket without waiting and sleeps between checks, so the wait runs on the caller's actor, such as a window's main actor, and a cancelled task or the timeout ends it.

**The user's settings** are `Desktop.shared.userSettings`, values by key that the application keeps between launches: `userSettings["showConfirmDialog"] = false`. The application configures them once, when it starts, with where each platform keeps them, as `UserSettings(appKit:win32:linux:)`: on macOS, a domain of `UserDefaults`; on Windows, the key `HKEY_CURRENT_USER\Software\<company>\<application>` of the registry; on Linux, the JSON file `$XDG_CONFIG_HOME/<directory>/settings.json`. `nil` for a platform keeps them only in memory there. Using them before they're configured is a programming error, since the settings of earlier launches wouldn't be there, and so is a key that differs only in case from another, since the registry's names don't tell them apart. A value is a `UserSetting`, one of the types that every store keeps as one of its own: a Boolean, an integer, a `Double`, a text, a list of texts or bytes. The settings are read when they're configured and kept in memory, so reading them never goes to the disk; each change is saved at once on macOS and on Windows, and on Linux, where the file is written whole, after the turn of the event loop in which it was made, and before the application terminates. JSON writes a whole `Double` as an integer, and the registry, which has no type for floating-point numbers, keeps a `Double` as its text, as other programs do; so `int` and `double` read a number of either kind or its text, and numbers of the same value are equal.

**Secrets**, such as the tokens of a login, don't belong in the user's settings, which are kept in the clear. `Desktop.shared.secrets` keeps them where the system keeps the user's secrets, encrypted with the user's login, under the application's identifier, `Desktop.shared.applicationID`: in the login keychain on macOS, through `SecItem` (`KeychainStore`); as generic credentials of the Credential Manager on Windows, `CRED_TYPE_GENERIC`, kept on this computer, through the layer's `WLReadCredential` and its siblings (`CredentialStore`); and in the default collection of the Secret Service on Linux, `org.freedesktop.secrets` on the session bus, through GIO's D-Bus (`SecretServiceStore`). Each port provides its store as `Secrets.platformStore()`. A secret is bytes or text kept by key: `try await Desktop.shared.secrets.set(token, for: "google.refresh-token")`, then `string(for:)`, `data(for:)`, `remove(_:)`, `keys()` and `removeAll()`. The rules are the same on every platform: a key is made of lower-case ASCII letters, digits, `.`, `_` and `-`, because the Credential Manager doesn't tell upper and lower case apart, and a secret has 2560 bytes at most, the Credential Manager's limit. Using the secrets without a valid `applicationID`, which is read at each call, or with a key that breaks the rule is a programming error, after which a release build throws `SecretsError.invalidName`. Nothing is kept in memory: each call goes to the store, on a queue of its own, one at a time and in order, because the system may ask the user first (to let the application use a keychain's item, or to unlock a collection) and the call waits for the answer, without blocking the main actor; on Linux, that queue, not GTK's thread, makes the Secret Service's calls, so the windows keep responding while the user answers. The errors say what happened: `unavailable` when there's no store, with a reason, `SecretsError.UnavailableReason`, that says what is missing (on Linux, `noSessionBus`, `noSecretService` or `noDefaultCollection`; on macOS, `lockedKeychain` or `noKeychain`; on Windows, `noLogonSession`), so that the application can tell the user what to do, `denied` when the user refused, `tooLarge`, and `failed` with what the system said, which goes to SwiftDuet's log too. The page never reaches them: it asks the window, through an `@Invocable` method.

**Web process groups** let windows share a process of the web engine, which `Desktop` makes and keeps: `let palettes = Desktop.shared.makeWebProcessGroup()`, then `Desktop.shared.attach(window, in: palettes)` for each of its windows. The first window of a group that is attached starts a process, and the others share the process of one of the group's attached windows; `Desktop.shared.webProcessGroups` lists a group from when one of its windows is attached until the last closes, after which the next window attached in it starts another process. Each window has a process of its own otherwise, which takes tens of megabytes, so a group is for windows that are light and come and go together, such as palettes: pages that share a process share its thread, so a long script in one holds up the others, and they end together if the process ends. A page of another site, such as an `ExternalPage`'s, has a process of its own all the same, because WebKit doesn't keep the pages of different sites in one. On Linux, a webview of a group is made with WebKitGTK's `related-view`, the view of another window of the group. On macOS, WebKit can do the same only through the configuration's `_relatedWebView`, a private API, so it follows the rule of `drawsBackground`: with the `ApplePrivateAPIs` trait, key-value coding sets it, and a test fails if WebKit stops sharing the process; without the trait, each window has a process of its own, with a warning in the log in debug builds. On Windows, WebView2 doesn't let an application choose a webview's process, so each window has one of its own, with a warning in debug builds.
**Status items** are icons of the application's in the menu bar on macOS, in the notification area of the taskbar on Windows and in the panel on Linux. A `StatusItem` is a class that the application subclasses, as it does `Window`, overriding `icon`, `toolTip`, `menu` and `window`, which are built from the state and read again with `update()`, as a menu bar is; `Desktop.shared.attach(_:)` shows one and keeps it until `detach(_:)`. A click opens the menu, which is a `Menu` whose items are at the top level, resolved as a menu bar's, when the item has no window and its `opensMenuOnClick` is true, as it is by default. Otherwise the item takes the clicks: the primary click calls its `didClick()`, and the secondary click, or one with Control, opens the menu, or calls `didClick()` too when there's none. `didClick()` shows and hides the window by default, and an item that overrides it can do anything else, such as attaching an ordinary window; SwiftDuet can't tell whether it was overridden, and whether a click opens the menu is decided before the click, so an item with a menu and no window says with `opensMenuOnClick` that it takes the clicks. The click doesn't activate the application, which a window that `didClick()` opens does with `activate()`. An item with neither a menu nor a window, whose `didClick()` isn't overridden, only informs: its clicks do nothing. The window is an ordinary `Window`, which the item attaches with itself, hidden, so that its page is ready; its `didLoad()` doesn't show it, it doesn't count for `terminatesAfterLastWindowClosed`, a click attaches it again if it was closed, and it's closed when the item is detached or gives another. When the item's `keepsWindowLoaded` is false, the window is attached only by a click and closed whenever it hides, on the main actor's next turn, so that its web process ends; `Window.hide()` and, on macOS, the popover's delegate tell the item that it hid. The click shows it once its page has loaded, unless `showsWindowBeforeLoading` is true, and a second click before then closes it; changing `keepsWindowLoaded` with `update()` attaches the window, hidden, or closes it if it's hidden. Giving a window that the application attached is a programming error. On macOS, `NativeWindow` shows a status item's window in an `NSPopover` whose arrow points at the icon, with the `.transient` behaviour, which closes it on a click elsewhere; its `NSWindow` is never shown, so the title, the position and the window's settings change nothing, and the size is the popover's. A click on the icon while the popover is shown closes it as the mouse goes down, so the button's action, sent on mouse down, ignores a click no later than the popover's closing. The tool tip is also the icon's label for accessibility. A `StatusItemIcon` holds a set of settings for each platform, named after its API as `WindowConfiguration`'s are, `appKit`, `win32` and `gtk`, because their icons differ in kind: on macOS, a symbol of SF Symbols or a PNG image, usually a template; on Windows, an `.ico` file or a PNG image, with others for a light and a dark taskbar; on Linux, a name in the icon theme and a PNG image. Its presets and modifiers set several at once: `png(_:light:dark:)` gives every platform the same PNG image, which each draws itself, without being converted, and is a template on macOS when it has no image for either appearance; `appleSFSymbol(_:)` gives macOS a symbol. When two of them change the same platform's image, the one applied last wins. An icon without an image for the platform is a programming error, after which the item takes no room. On macOS, the item is an `NSStatusItem`, whose `NSMenu` a `MenuBarRenderer` changes in place; with a window, the menu is given to the item only for a secondary click, so that the button's action decides. On Windows, the item is an icon of `Shell_NotifyIcon`'s, with version 4, whose messages go to a hidden top-level window of the windows' thread, top-level so that it receives `TaskbarCreated`, which adds the icon again after Explorer restarts. The layer chooses the image for the taskbar's colour, from `SystemUsesLightTheme`, makes it in the size of the notification area's icons on the main screen, and makes it again when the colour or the scale changes. It opens the menu itself, with `TrackPopupMenuEx`, as soon as the icon is clicked: unless the item takes the clicks, with either button; if it does, with the secondary, while the primary is an event that calls `didClick()`. A status item's window has no frame, no button in the taskbar and stays above the others; `NativeWindow` moves it beside the icon, within the area that the taskbar leaves, before activating it, and hides it when it loses the focus. A click on the icon while the window is shown takes the focus from it before the click arrives, so a click that comes within a second of the window hiding with the pointer over the icon is ignored. On Linux, GTK 4 has no tray icon, so the item is a StatusNotifierItem, with its menu exported through `com.canonical.dbusmenu`, both written with GDBus by a `GTKStatusItem` on GTK's thread, where GLib calls their methods. Each item has a connection of its own to the session bus, on which it owns `org.kde.StatusNotifierItem-<process>-<number>` and exports `/StatusNotifierItem` and `/MenuBar`, the paths that the specification gives, and registers that name with the `StatusNotifierWatcher` once it owns it and a watcher exists, and again whenever a watcher appears. Detaching the item releases the name and the connection, which GLib closes once its pending messages are done; closing it at once would interrupt the watch of the watcher's name as it starts. The panel draws the icon and the menu: `IconName` is the icon's name in the theme, `IconPixmap` its PNG image, downloaded from a `GdkTexture` as ARGB pixels, not premultiplied, in the network's byte order, and `Status` is `Passive`, which hides the icon, while there's no image. `ItemIsMenu` is true for an item with a menu that doesn't take the clicks, so that the panel opens the menu with either click; for one that takes them, `Activate` calls `didClick()`, and the menu's path is `/NO_DBUSMENU` when there's none, so that the secondary click calls `ContextMenu`, which calls it too. The specification has no signal for `ItemIsMenu` and `Menu`, so their changes emit `NewStatus` as well as `PropertiesChanged`, after which KDE's and Xfce's panels read every property again. The menu's items keep their identifiers, and its separators are numbered from 0x10000; a change emits `LayoutUpdated` with a new revision, and a `clicked` event chooses the item. A status item's window has no frame and isn't resizable; GTK 4 can't place it, so the desktop chooses where it goes. It hides when it loses the focus, and since the panel doesn't say where the pointer is, a click that comes within half a second of the window hiding is ignored. The token of `ProvideXdgActivationToken` is given to the window as its startup identifier before it's presented, so that a compositor on Wayland gives it the focus. `StatusItem.isAvailable` asks D-Bus whether a watcher exists and says that a host is registered; it's always true on macOS and Windows. A status item doesn't keep the application running, and on macOS `showsDockIcon = false` sets the `.accessory` activation policy, so that an application that lives in the menu bar has no icon in the Dock and doesn't become active when it launches; it can be changed while the application runs.

**The clipboard** is the system's, `Clipboard.shared`, a singleton of its own beside `Desktop`, because it belongs to no window. It holds what every platform has in common: text, an image as the bytes of a PNG image, or files, as a file manager copies them. Each is read with an `async` method, `text()`, `pngImage()` or `fileURLs()`, which returns `nil` when the clipboard has none, and written with one that replaces whatever the clipboard had, `setText(_:)`, `setPNGImage(_:)` or `setFileURLs(_:)`; `clear()` empties it. Like a file dialog, it needs no new piece between the two halves: the page invokes a method that reads or writes it, rather than using `navigator.clipboard`, whose rules differ in each webview. Reading waits because GDK reads asynchronously, and on Windows another application may hold the clipboard for a moment; a read made after a write sees what was written. A file manager puts other things beside the files it copies: the Finder, their names as text and their icon as an image; Linux's, their paths or URLs as text. So while the clipboard has files, `text()` and `pngImage()` return `nil` on every platform. An image that the clipboard has in another format is converted to PNG, and one that is written is offered as PNG and in the platform's other usual format, for the applications that don't read PNG. Bytes that aren't a PNG image, no files and URLs that aren't of files are programming errors, which leave the clipboard as it was. So is using it before `run()`, because on Windows and Linux it's used on the thread that the application starts; afterwards, reading returns `nil` and writing does nothing. On macOS, the clipboard is `NSPasteboard.general`: an image is written as PNG and TIFF, in one item, and files as file URLs, one item each.

### 3.2 `Window`: the lifecycle

A window goes through three states:

```mermaid
stateDiagram-v2
    [*] --> Detached: init(title:size:position:configuration:)
    Detached --> Attached: Desktop.shared.attach(_:)
    Attached --> Visible: show()
    Visible --> Attached: hide()
    Attached --> Detached: close
    Visible --> Detached: close
    Detached --> [*]: no references
```

A **detached** window only holds its configuration and its state: title, size, position. Nothing native exists, so windows are cheap to create. **Attaching** it creates the native window and the webview, both hidden, reads its `page` and starts loading it. When the page has loaded, `didLoad()` shows the window by default, so the user never sees a blank page; a subclass overrides `didLoad()` to show it at another time or keep it hidden. **Closing** first closes the windows it owns, then destroys the native objects, calls `didClose()`, and `Desktop` lets the window go. The Swift object keeps its configuration and state, and can be attached again, which reads its page again and loads it. The lifecycle never depends on `deinit`.

The user closes a window with the close button or ⌘W, and the window is first asked `shouldClose()`. This method is `async` because the answer may depend on the page, which runs in another process. Code closes a window with `close()`, which doesn't ask.

**Size and position** follow the conventions of Windows and Linux rather than macOS's, because they are the more common ones: `size` is the size of the content area, where the page is, without the title bar; `position` is the window's top-left corner, measured from the top-left corner of the main screen. The limits of the size, set in the configuration, bound what the user, and the code, can do. A window created without a size fits its page once, when the page first loads: a better starting point than a fixed size, though not a promise to follow the page afterwards. `position` is optional because some platforms, such as Linux with GTK 4, don't let applications know or choose where their windows are; there, setting it is ignored, with a warning in the log.

**Where a window appears** is a `WindowPosition`, given to `init`: a corner or side of the screen's visible area (`.bottomRight`, `.topLeft(margin: 40)`…), beside another window, aligned along that side (`.beside(main, .rightTop)`, `.beside(main, .rightMiddle)`, `.beside(main, .belowCenter)`…), or a point. Without one, windows cascade: the first is centred, and each of the next appears down and to the right of the last attached window, so windows never appear on top of each other. Positions are worked out in the core, from the frame and the screen's visible area that each port reports, so they mean the same everywhere. A window sized to fit its page is placed again with its new size, and a window attached again appears where it was.

**Maximising** has no exact equivalent on macOS, where the green button means full screen. So a macOS window counts as maximised when it is in full screen or covers more than 90% of its screen's available area. The rule is evaluated when a resize ends, and `didMaximize()` and `didRestore()` report only changes. A window minimises, maximises and restores itself with `minimize()`, `maximize()` and `restore()`, which a page that draws its own buttons calls through an `@Invocable`, as it calls `close()`; on macOS, `maximize()` zooms the window, as double-clicking its title bar does, and `restore()` zooms it back or takes it out of full screen. They do what the window's buttons would, so a window can't be minimised without its minimise button, nor maximised if the user can't resize it, and a hidden window or a status item's is neither. The system does it a moment later, after its animation, so `isMinimized` and `isMaximized` are what the window was last told, and change just before `didMinimize()`, `didMaximize()` or `didRestore()` is called.

**The mouse and activation.** JavaScript has the page's mouse events, but the webview may not send them to a window that isn't active. So `Window` reports whether the mouse entered or left its content area, with `mouseDidEnter()` and `mouseDidLeave()`, in inactive windows and inactive applications too. The two always alternate: a window that disappears from under the mouse, other than by closing, reports that the mouse left. `activate()` makes a window active: it shows it, even if it was minimised, gives it the keyboard, and asks the system to activate the application, which `show()` doesn't. The system may refuse. On Linux, Wayland's desktops give the focus only with a token from a click or a key that the user pressed in the window that has it, and GNOME answers any other request, even between an application's own windows, with a notification that the window is ready; so on Wayland, `activate()` shows a hidden or minimised window, but doesn't ask to activate one on the screen, which becomes active when the user chooses it, and on X11 it asks only while one of the application's windows has the focus. The request is refused quietly there, as on macOS. A window that only needs the user to look, because something happened in it while they were elsewhere, asks for their attention with `requestAttention(_:)`, as Tauri's `requestUserAttention` does, without activating anything: an `AttentionRequest`, `.informational` or `.critical`, says how insistently, and each platform draws attention its own way. On macOS, the application's icon in the Dock bounces, once or until the application is activated; on Windows, the window's button in the taskbar flashes, with its title bar too for a critical request; on Linux, GTK 4 has no way to ask, so nothing happens. The request ends when the user comes to the application, on macOS, or to the window, on Windows, or with `cancelAttentionRequest()`, `hide()` or closing, and a new one replaces the window's last. Nothing happens while the user is already there, or while the window is hidden.

**The kind of window**, its frame and buttons, the limits of its size and the window that owns it, is a `WindowConfiguration`, given to `init` and fixed for the window's life; the window's own properties hold only its current state. Windows differ too much between platforms for settings that mean the same everywhere, so the configuration holds only each platform's settings, named after that platform's API: `appKit`, `win32` and `gtk`, of which only the running platform's are used. What is shared is the vocabulary on top: presets, such as `.normal`, `.tool` and `.tool(owner:)`, and modifiers, such as `.minimumSize(_:)` or `.closable(false)`, which return a copy and change the settings of every platform that can do what they ask. A tool window belongs either to the application, `.tool`, or to a window, `.tool(owner:)`. The application's lives until it's closed or the application terminates, and stays above the window the user is working in; a window's closes when its owner closes, first, without being asked `shouldClose()`. Some platforms only keep a tool window above a window that owns it, such as Windows with its owned windows and GTK 4 with its transient parent, so there the application's tool windows are owned by the window activated last, and change owner as the user moves between windows. Tool windows don't keep the application running: when `terminatesAfterLastWindowClosed` is on, it terminates after its last other window closes, and they close with it. The core reads what it needs from a configuration, the limits of the size, the owner and whether the window is a tool window, through properties that each port provides. On macOS, by the system's convention, the first click in an inactive window only activates it; `appKit.acceptsFirstMouse` lets it reach the page too, as it always does on Windows and Linux, and tool windows have it.

**Transparency and frames** follow the same pattern. `.transparent(true)` removes the backgrounds of both the window and the page, so the page's CSS decides what shows. A HUD panel or a material behind the page (on macOS, `NSVisualEffectView`) needs only the page's background removed, which is a setting of its own, `webViewDrawsBackground`, set explicitly; the `hud: true` of the tool presets sets it with `hudWindow`, as `.transparent(true)` sets its settings together. WebKit offers no public way to do that on macOS, so SwiftDuet uses `drawsBackground` through key-value coding, as other frameworks do, and a test fails if WebKit stops accepting it. Because the App Store's rules don't allow private APIs, that code is only compiled when the package's `ApplePrivateAPIs` trait is enabled, and it isn't by default. Without it, the page stays opaque, with a warning in the log in debug builds and nothing in release builds. Any other use of a private API of Apple's must follow the same rule. The webview itself fades with `Window.webViewOpacity`, from 0 to 1, which belongs to the window's state rather than to its configuration, because it may change while the window is shown: on macOS it's the `WKWebView`'s `alphaValue`, and on Linux the opacity of WebKitGTK's widget. On Windows, WebView2 shows the page in a window of its own, which it can't draw translucent, so the webview is hidden below 0.5 and opaque from 0.5 up, with the controller's `IsVisible`, which the window also turns off while it's hidden or minimised; while hidden, Chromium throttles the page's animations and some of its tasks. `.backgroundColor(_:)` avoids the white flash while a window opens: its colour, without alpha, paints the window and, where it's public, the webview's own background (WebView2's `DefaultBackgroundColor`, WebKitGTK's background colour), which also shows wherever a loaded page doesn't paint. WKWebView has no public setting for it, so on macOS the webview stays invisible (`alphaValue` 0, combined with `webViewOpacity`) until its first page finishes loading or fails to, and the window's colour shows. `.transparent(_:)` removes it. `.frameless(true)` removes the title bar: the page fills the window, and the user moves the window by dragging the elements the page marks with `data-be-drag` (section 4.3). A window without a title bar still becomes the key window and answers Close and Minimize in the menu, and its page draws the buttons, which call `close()`, `minimize()`, `maximize()` and `restore()`.

**Developer tools**, the web engine's, show a page's console, elements, styles, scripts and network requests. A page can be inspected in debug builds and not in release builds, unless `.inspectable(_:)` says otherwise; SwiftDuet knows the build from `DEBUG`, which SwiftPM defines in every package of a debug build. The setting is `webViewIsInspectable` on each platform: on macOS, `WKWebView`'s `isInspectable`, with which the page appears in Safari's Develop menu, which opens Web Inspector on it; it needs macOS 13.3, and earlier versions ignore the setting. On Windows, WebView2's `AreDevToolsEnabled`, with which F12, Ctrl+Shift+I and Inspect in the page's context menu open the developer tools in a window of their own; the DevTools protocol, with which the layer gives the page its editing keys, works either way. On Linux, WebKitGTK's `enable-developer-extras`, with which Inspect Element in the page's context menu opens Web Inspector. The webviews that print documents are never inspectable.

**Shapes** cut a window without a frame to something other than a rectangle, without transparency. The window says its shape by overriding `shape(for:)`, which receives the size of the content area and returns a `WindowShape`: the whole `.rectangle`, the default; a `.roundedRectangle` whose corners are quarter circles or continuous curves, like those of macOS's windows; the inside of a `ShapePath`, of lines and Bézier curves measured from the content area's top-left corner; or the opaque parts of a PNG image, cut in nine parts by `EdgeInsets`, whose corners keep their size while the rest stretches. SwiftDuet asks for the shape when the window is attached, at each new size, while the user resizes it too, and after `invalidateShape()`, so the shape follows the window and can depend on its size and its state. On macOS, the window's content view holds the page in a view whose layer's mask is the shape, so the page, background and all, is cut, and no private API is needed: the window around it is made transparent and its shadow is worked out again. AppKit sends a window the clicks of its whole rectangle, so, while it has a shape, SwiftDuet follows the mouse with event monitors and makes the window ignore it over the parts that the shape leaves out, where the clicks reach what is behind; the mouse counts as outside there for `mouseDidEnter()` and `mouseDidLeave()`. AppKit resizes a window by the edges and corners of its rectangle, which large rounded corners leave out, so a window that the user can resize keeps the mouse in a margin along its rectangle, 4 points wide and 8 at the corners, as ordinary windows have an invisible margin to be resized by; its content view leaves out the points outside the shape, so their clicks reach the window's frame view, which resizes it, and never the page. In full screen, the window is a rectangle. A shape for a window with a frame, or for a status item's, and a shape that can't be drawn, such as a negative radius, are programming errors, and the window stays rectangular. Windows and Linux don't draw shapes yet: there `shape(for:)` isn't called.

**Native views above the page** are the platform's own views that a window shows over its page, for what the page can't show itself, such as a map or a view of SwiftUI. Every platform has the same two methods, each taking its own type of view: `addOverlay(_:)` adds a view above the page and the views added before it, and `removeOverlays(where:)` removes those that a closure chooses. macOS has them, with AppKit's `NSView`; Windows, with a `Win32Overlay`, a window of Win32's that the application fills; and Linux, with a `GTKOverlay`, a widget of GTK's that the application fills. On macOS, they're views rather than view controllers, because the window is already the controller, and an `NSHostingView`, a controller's `view` or any view of the application's fits. The page keeps the layout: it leaves an empty element where the view goes, measures it with `getBoundingClientRect()`, and tells the window through an `@Invocable` method, which gives the view that frame. So a frame is measured in points from the top-left corner of the content area, as the page measures its elements: on macOS, the webview and the overlays share a flipped container, which is the effect's subview with a visual effect; on Windows, the layer turns the points into the pixels of the window's screen; on Linux, GTK measures in points too, and the frame is measured from the webview's corner, below the menu bar. An overlay takes the clicks within its frame, and the rest reach the page, without hit testing of SwiftDuet's own. It stays above everything that the page draws, isn't clipped or scrolled by the page's elements, and follows the page's layout a moment later, the time that a message takes. The overlays belong to the native window: closing the window removes them, and leaves the views, with what is in them, to the application, so a window adds them again in `didAttach()`, and adding one to a window that isn't attached is a programming error. A status item's window shows them in its popover. The two methods take a platform's own types, so each platform declares them in an extension of `Window` in its own directory, `Platforms/AppKit/Window+AppKitSpecific.swift`, `Platforms/Win32/Window+Win32Specific.swift` and `Platforms/GTK/Window+GTKSpecific.swift`, and an application calls them within the platform's condition, such as `#if os(macOS)`. How Windows's and Linux's work is in section 4.7.

**File dialogs** are the system's own, and only Swift shows them: `await present(.openFile)` shows one over the window and returns what the user chose, and `Desktop.shared.present(_:)` shows one without a window. They need no new piece between the two halves: the page invokes a method, which shows the dialog in a `Task` and publishes the result with `@Tell`, so the page learns only what Swift tells it. A `FileDialog` follows the pattern of `WindowConfiguration`: presets that say what the user chooses, modifiers, and each platform's settings underneath. The preset also decides the type of the answer, `URL?` or `[URL]`, and cancelling is an answer like any other, `nil` or an empty array. A window shows one dialog at a time and ignores a request made meanwhile, as it does with a second request to close. Closing the window, or cancelling the task, dismisses the dialog as if the user had cancelled it. On macOS, a dialog over a window on the screen is a sheet, and never stops the application from being asked to terminate. On Windows, it's shown by a call that returns when the dialog ends, made from the message loop rather than from a main-actor task, so that the other tasks go on. On Linux, it's GTK's `GtkFileDialog`, the desktop's own through its portal, which answers asynchronously on GTK's thread.

**Dropped files and images** reach a window whose configuration enables `.acceptsFileDrops(true)`. The option is off by default so that other windows keep the web engine's standard HTML5 drag and drop unchanged.

The page marks drop zones with the `data-be-drop` attribute, whose value names the zone. While a drag carrying files or an image hovers over the window, the zone under the pointer receives the `data-be-drop-active` attribute so CSS can highlight it. An attribute is used instead of a class because frontend frameworks that overwrite `className` would strip a class.

When the user drops on a zone, Swift receives the payload and anything dropped outside a zone is ignored:

- **Files** call `didDropFiles(_:on:)` with their file URLs and the zone name.
- **Non-file images** (such as an image dragged from a web page in a browser) call `didDropImage(_:type:on:)` with the raw bytes provided by the source application—without conversion—and their MIME type (such as `image/webp`). Browsers supply only image bytes rather than a file, in a different form on each platform (section 4.7).

File paths and image bytes never reach the page; the page only reports which zone lies under a point. The window keeps the data in Swift and publishes whatever state the page should display. Drags that originate inside the application itself—such as dragging one of the page's own images—stay with the page on every platform.

On macOS, `PageWebView` (the webview subclass) intercepts drags from other applications that carry file URLs or an image before WebKit sees them. It handles `draggingEntered(_:)`, `draggingUpdated(_:)`, `draggingExited(_:)`, `prepareForDragOperation(_:)`, `performDragOperation(_:)` and `concludeDragOperation(_:)` without calling `super`, and forwards every other drag to WebKit. As a result, the page receives no HTML5 drag events for intercepted drags. Files take precedence over images; when only an image is present, SwiftDuet picks the first type on the drag's first item that maps to an image MIME type (for example, `org.webmproject.webp` from Safari before its fallback `public.tiff`). The drag offers the copy operation only after the page has sent `hello`. How `be.js` resolves the active zone is described in section 4.3, and the Windows and Linux implementations are in section 4.7.

**Printing** shows the system's print dialog over the window and prints a document that Swift gives it: `await present(.print(.pdf(data)))`, an overload of the same `present(_:)`, which leaves Swift's own `print` free in a window's code. Like a file dialog, it needs no new piece between the two halves: the page asks by invoking a method, and what it made, such as a PDF document from a JavaScript library, arrives as an argument (`Data` travels as Base64). The document is a `PrintDocument`: a `Page`, of any kind, or a PDF document, as bytes or a file. A page is loaded by a hidden webview of its own, served as the window's page would be, with the window's `Content-Security-Policy` and the files beside a `LocalPage`, but without `be.js` or the bridge, and it's printed after its `load` event, laid out by its CSS for print (`@page`, `@media print`). A `PrintDialog` follows the pattern of `FileDialog`, with each platform's settings under a few modifiers, such as `.orientation(_:)` and `.showsDialog(false)`, which prints at once to the default printer. The answer is a `PrintOutcome`: printed, cancelled or failed. A window shows one dialog at a time, whether it chooses files or prints, and closing the window, or cancelling the task, dismisses it. The window must be on the screen: a minimised one is restored first. On macOS, the print panel is a sheet, run with `runModal(for:…)`, never with `run()`, whose nested loop would stop the main actor; a page is printed by WebKit, and a PDF document by PDFKit. On Windows, the system's `PrintDlgEx` is shown on the windows' thread, while the document loads, and WebView2 prints it, a PDF document in its own viewer, with what the user chose. On Linux, GTK's `GtkPrintDialog` is shown while the document loads, a page is printed by WebKit's `WebKitPrintOperation` with what the user chose, and a PDF document by GTK, after the dialog with `gtk_print_dialog_print_file`, or to the default printer with a `GtkPrintJob`; a file that doesn't start as a PDF document does fails, since a printer may take it as it is. Printing the window's own page, as `window.print()` would, isn't part of it: the document is always the application's.

**Modal dialogs** ask the user something over a window and do what the chosen button says: `await present(.binaryOption(message: "Leave without saving?", primaryTitle: "Leave", primaryAction: { _ in close() }))`, another overload of `present(_:)`. Like the other dialogs, they need no new piece between the two halves: the page invokes a method, which presents the dialog in a `Task`. A `ModalDialog` has a `ModalDialogMessage`, a title and a message, where an empty title shows `Desktop.shared.standardTexts.dialogTitle`, “Dialog” unless the application translates it; its `inputs`, `ModalDialogField`s, text fields in which the user types besides choosing a button, none by default, each with a title shown over it, or none if it's empty, a text it starts with, and `hideCharacters`, which shows dots instead of the characters, as for a password; and its buttons, `ModalDialogAction`s, each with an action of its own, which receives the texts of the fields as `[String]`, in the order of `inputs`, or an empty array without fields. The application converts the texts, to numbers for instance. The order of the actions has a meaning: the last is the primary one, which the Return key chooses, and each platform lays out the others in its own way. One action may be the cancel action, marked with `.cancel()`, which the Escape key chooses; more than one is a programming error, which leaves none. When the dialog ends, its `beforeAnyAction` runs, then the action, and `present(_:)` returns after both. `.acknowledgement(message:)` has one button, and `.binaryOption(message:)` a secondary one, which is the cancel action, and a primary one; unless they're given titles of their own, the buttons have the standard texts' `okButton` and `cancelButton`, read when the dialog is made. A window shows one dialog at a time, of any kind. A dialog that is ignored, or dismissed because the window closes or the task is cancelled, runs the cancel action, if there's one, and no action otherwise, as a file dialog answers as if the user had cancelled; the action receives the texts the fields had when the dialog was dismissed, or their initial values if it wasn't shown. The window must be on the screen: a minimised one is restored first. On macOS, the dialog is an `NSAlert`, shown as a sheet, never with `runModal()`; its buttons are added in the reverse order, since its first is the primary one, and the dialog takes the Escape key itself, with a local monitor of events, because `NSAlert` gives it to a button titled “Cancel”, and the Return key in a field, which reaches no button otherwise, to choose the primary one, unless an input method is composing text; the fields are its accessory view, a column of `NSTextField`s, or `NSSecureTextField`s, each under its title, and the first has the keyboard. On Windows and Linux, neither `TaskDialogIndirect` nor `GtkAlertDialog` has text fields, so the dialog is one of SwiftDuet's own. On Linux, it's drawn inside the window, as libadwaita's `AdwAlertDialog` is, by widgets of GTK's own on GTK's thread: a layer in a `GtkOverlay` over the menu bar and the content, slightly darkened, with a panel in its centre in the theme's colours, the title in bold and the message centred above the fields, each under its title, and the buttons in a row in the actions' order, the primary one at the trailing end, as GNOME puts it, with the style of a suggested action. It creates no surface of its own, because with GTK's OpenGL renderer creating and destroying one can block GTK's thread in the graphics driver for more than a second. While it's shown, the content and the menu bar receive none of the user's clicks and keys, and the menu bar's shortcuts don't work; the application's other windows go on. The primary button is the window's default, which the Return key in a field chooses, and has the keyboard when there's no field, and the first field otherwise; the dialog takes the Escape key, and chooses the cancel action's button, or nothing. On Windows, it's a dialog of the system's class, made from an empty template on the windows' thread, with the system's controls: the title in bold, the message under it and the fields under the message, each under its title, on the window's colour, and the buttons on a band below, at the trailing end, in the actions' order, the primary one at the end, as on Linux and macOS, although Windows's own dialogs put it first; its caption is the window's title. It's modeless, so it holds no thread: the thread's loop gives it the keyboard's messages, which the dialog manager turns into moving between the controls with Tab and choosing the default button, the primary one, with Return and the cancel action's with Escape or the close button, which is disabled when there's no cancel action. The window is disabled while it's shown, as a modal dialog's owner is, so it receives none of the user's clicks and keys, and the menu bar's shortcuts don't work there; the application's other windows go on. The first field has the keyboard, with its text selected, or else the primary button. The fonts and the places of the controls follow the scale of the window's screen.

**Menus** are values, like a configuration: a `MenuBar` of `Menu`s, whose `MenuItem`s run a closure on the main actor, open a submenu, or are one of the standard items that do what the system does, such as `.quit`, `.copy` or `.close`. The standard items and the presets, such as `Menu.edit` and `MenuBar.standard`, take their titles from `Desktop.shared.standardTexts`, a `StandardTexts` that starts as the platform's texts, in English, and that an application translates once, before `run()`; they read it when they're made, on the main actor, so `MenuItem.title` is the title shown, a title given to one item with `.title(_:)` takes its place, and a change reaches the menus when they're read again. They're written with result builders, which take `if`, `for` and `#if`, so a menu bar is built from the state, as a page is, and a menu that is disabled disables its items, with their shortcuts. A window gives its own by overriding `menuBar`, and the application gives its own through its delegate's `menuBar`, in the same way. SwiftDuet reads the window's when the window is attached, and the application's when it starts to run, and each again when `updateMenuBar()` is called. The menus are given to the platform, with the state of each item, rather than asked for when they open, because on Windows they open on the windows' thread, which can't wait for the main actor. Little is lost when only part of a menu bar changes: each item keeps an identifier while its path of titles stays the same, macOS changes its `NSMenuItem`s in place, Windows makes a menu bar again only when it differs, and a choice that arrives after a change finds the same item, or none. The actions can capture the window, because SwiftDuet keeps them only while the menu bar is shown.

macOS has a single menu bar, at the top of the screen. It's the main window's, if that window has one, and otherwise the application's, whose default is `MenuBar.standard`, with the Edit menu without which the page has no copy and paste. A panel never becomes the main window, so its own menu bar is never shown. On Windows and Linux, a menu bar belongs to a window: a window shows its own, and the application's is shown by the window attached when no other was, if it has none of its own, and its shortcuts work only there; when that window closes, the others have none. A window without a frame has no room for a menu bar, but its shortcuts work. Each platform has its own standard items, and leaves out the others, with the separators and the menus left empty: the application menu and the Window menu are macOS's, and Exit, which belongs at the end of the File menu on Windows, is written with `#if`. In a title, `&` marks the mnemonic that Windows and GTK underline, and macOS leaves out the first `&` of a title, with `wmm`, an internal modifier of `String`, when it makes the menus.

A shortcut is a key and its modifiers, of which `.command` is ⌘ on macOS and Ctrl on Windows and Linux. Those of the application's items, and of the standard items that don't edit, reach the menu before the page, which doesn't receive the key; those of the editing items reach the page first, and then the webview, as in a browser. The order is the same on both platforms, because WebView2 offers only that one: on macOS, the webview asks the menu bar before WebKit gives the page the key. A disabled item leaves its key to the page. The shortcuts are checked when the menu bar is read, and these are programming errors: an uppercase letter, a shortcut that reaches the menu first without a modifier other than Shift, unless it's a function key, because it would take from the page a key that types or edits, and a shortcut that another item of the menu bar has.

### 3.3 `Page`: what a window shows

`Page` is a protocol: a page answers its own requests, as a web server would. SwiftDuet comes with four kinds: `LocalPage`, a frontend bundled with the application, served from the directory of its index file; `LiteralPage`, a small HTML page generated in code; `ExternalPage`, a URL such as a development server with live reload, for development only; and `WebSitePage`, a page of another site, such as the login of a service that gives the application a token only through a page shown inside it. A window says which page it shows by overriding `page`, as it gives its menus by overriding `menuBar`: the page belongs to the class, beside its `@Exposed` path, which says where the code generated for that page goes, and it may depend on the window's state, or on a trait, such as a development server with `HotReloadable`. SwiftDuet reads it when the window is attached, and again when `updatePage()` is called, which loads the page only if it differs from the one shown, comparing them as `AnyHashable`. It loads the page again, too, when the web engine's process that shows it ends, as it does when it crashes or when the system takes its memory back, which leaves the window blank: at once if the window is shown, and when it's next shown otherwise, so that a hidden window doesn't appear by itself when `didLoad()` shows it. A page that makes its process end more than three times in a minute isn't loaded again: the window stays blank, with an error in the log. On Windows, that's when WebView2's renderer process ends; when its browser process ends, the webview ends with it, and the window stays blank. So `Window`'s only initializer, `init(title:size:position:configuration:)`, takes no page, and a subclass with nothing to set up needs no initializer of its own. A window that doesn't override `page` is a programming error, the first time it's attached, after which it shows a small page that names the class and says that it doesn't override `page`; Swift has no abstract members, so the compiler can't require the override. Calling `updatePage()` while `page` is being read is a programming error too, and does nothing. The application's own types conform to `Page` to serve a frontend from an archive, a database or wherever it keeps it, and are returned from `page` as they are. All but an `ExternalPage` and a `WebSitePage` are served by SwiftDuet itself, under the same rules (section 4.1); those two are loaded from their URLs, and SwiftDuet recognises them by their types. A `WebSitePage` isn't the application's, so it gets neither `be.js` nor the bridge, and its main frame may go anywhere on the web, as a login goes from the service to the provider of the user's identity. It may have a `callback`, the URL to which the site returns with the token or a code: a navigation that reaches it, by its scheme, its origin and the start of its path, is cancelled before anything is loaded, and its URL is given to the window's `didReachCallback(_:)`, so it never leaves the application. The callback is data rather than a method that decides each navigation, because WebView2 decides navigations on the windows' thread, which can't wait for the main actor, and can't put the decision off (section A.6). Whatever its page, a window knows where it is: `currentLocation` is the address of the page shown, and `didChangeLocation(to:)` is called when it changes, whether the page goes to another, a server redirects it, or the page changes its own address with `history.pushState` or a link to one of its sections. On macOS it follows `WKWebView.url`, on Windows WebView2's `SourceChanged`, and on Linux WebKitGTK's `uri`; WebKit shows the address of a page that it was told to load before the navigation is decided, so an address that reaches the callback is left out. A page says where the window starts with `startPath`, the root by default, and `startQueryItems`, the query it starts with, none by default; a `LocalPage` starts at its index file, so that the relative paths in it resolve beside it. The query is what lets one frontend start in different states, such as a settings window at one of its tabs, which it reads from `location.search`; `LocalPage`, `LiteralPage` and `CassettePage` take it as `queryItems:`, and an `ExternalPage` keeps that of its URL. The query is given apart from the path, so that SwiftDuet encodes it, `&`, `=`, `+` and `#` included, and the page reads back what was written; a `?` in `startPath` is a programming error. A request keeps its query, in `PageRequest.queryItems`, and the pages that come with SwiftDuet answer it as they would without one, so `app.js?v=2` is `app.js`.

`LocalPage`, `LiteralPage` and `CassettePage` take a closure too, `overrides:`, which is asked about each request before the page, and answers it or returns `nil` to leave it to the page. An application that makes a few responses in code, such as a `/receipt.json` beside the files of its frontend, needs no type of its own for them. The closure's responses follow the rules of any page's (section 4.1). Closures can't be compared, so two pages that differ only in theirs are equal, and `updatePage()` keeps the one that's loaded, with its closure. An `ExternalPage` has none: its own server answers its requests, so those responses are made there.

The optional `Cassette` module adds a fourth kind, `CassettePage`, which serves a page from a cassette: an archive of the page's files, of SwiftDuet's own format, which the application can embed in its executable (section 4.1). An application that doesn't import the module doesn't carry it, and SwiftDuet itself knows nothing of it: the page is one more conformance to `Page`, which starts where its `startPath` says. Another optional module, `CassettePacking`, adds `Cassette.pack(_:to:)`, for the applications that make cassettes; it's apart so that those that only show them don't carry the compressor.

### 3.4 Exposing a window: `@Exposed`, `@Tell` and `@Invocable`

A window shares its state and methods with its page through macros. `@Tell` turns a property into published state: every assignment sends the new value to the page, either only when it changes (`.onChange`, which needs `Equatable`) or always (`.always`). `@Invocable` lets the page call a method by name, with arguments decoded from JSON and a result, or a thrown error, sent back. Both take an optional JavaScript name; for methods, it also resolves overloads, which JavaScript doesn't have.

Each macro sees only its own declaration, but sending all the state when a page starts, or routing an invocation to the right method, needs a view of the whole class. That is what `@Exposed`, applied to the class, provides: it generates a table of the class's published properties, invocable methods and questions. With inheritance, each table chains to its superclass's, so a subclass adds state and methods without losing its parent's. Names repeated across a hierarchy can only be seen at run time, so they are checked when the class is first used. `@Exposed` also takes an optional path, which only the generator reads (section 3.6).

`@Invocable` methods are synchronous, on purpose. An action changes the state, and asynchronous work runs in a `Task` that changes the state as it progresses. The page sees progress through `@Tell`, and the method's reply arrives at once.

Changes are sent immediately, in order, and never batched. So that the page never sees an intermediate state, the interface's data is best gathered into one *view model* structure, published with a single `@Tell`, and changed by assigning a modified copy once per action.

### 3.5 Asking the page: `@Ask`

`@Ask` is the one place where Swift waits for the frontend. A window declares each question as a method without a body: the parameters are the question's arguments, and the return type is the type of the answer. The macro writes the body, which asks the page and returns its answer; the page answers with a handler registered with `be.answer`:

```swift
@Ask func canClose() async throws(AskError) -> Bool

override func shouldClose() async -> Bool {
    (try? await canClose()) ?? true
}
```

```js
be.answer("canClose", async () => !editor.dirty || await confirmDialog("Save changes?"))
```

Declaring the questions, rather than asking by name at each call, gives each question one name and one type of answer, which the compiler checks in Swift and the generated code (section 3.6) checks in the page. A method is the most readable declaration Swift offers for this: an enum of questions, like `CodingKeys`, has nowhere to hold the type of each answer.

Waiting for another process is where things can go wrong: the page may still be loading, may have no handler, may be stuck in an endless loop, or may navigate away. So every question has a time limit, given in the attribute (10 seconds unless it says otherwise), is cancelled when the page changes or the window closes, waits for a page that hasn't started yet, and reports every failure as an `AskError` the caller can handle. A question asked where there can be no answer, such as from a detached window, is a programming error. `shouldClose()` doesn't ask the page by default; a window that wants to ask overrides it.

`@Ask` reopens, a little, a door the design otherwise keeps closed: a question whose answer is ignored is, in practice, an order to the interface. It is meant for questions, so an `@Ask` method must return an answer.

### 3.6 Typed frontends: `sd-cli generate`

`be` is untyped: a misspelt name or an argument of the wrong type only fails when the page runs. `sd-cli generate`, a subcommand of the package's command-line tool, `sd-cli`, reads the Swift code with swift-syntax and writes, for each class marked `@Exposed("path")`, a TypeScript file, or JavaScript with JSDoc types, with the window's state, methods and questions, typed:

```swift
@Exposed("../Web/Clicker.ts") final class Clicker: Window { … }
```

```ts
import { Clicker } from "./Clicker.js"

Clicker.listen("count", count => display.textContent = String(count))
await Clicker.click("up")
Clicker.answer("canClose", () => Clicker.state.count === 0)
```

Each window becomes one frozen object named after its class, so a page imports the windows it talks to by name, and several windows can share a file. The object is a thin layer over `be`, with types: it adds no state and no behaviour, and the frontend can still use `be` directly. The state is published as a function to listen to and a value to read, which is the shape that React's `useSyncExternalStore`, and the stores of other frameworks, expect:

```ts
const count = useSyncExternalStore(callback => Clicker.listen("count", callback), () => Clicker.state.count)
```

An `@Invocable` method takes one parameter per Swift parameter, in order, or a single object with `arguments: .object`; the same option decides how an `@Ask` handler receives its arguments. The messages don't change: they always carry an object.

The generator reads syntax, not compiled types, so it knows only what the files it reads declare. It follows the types the windows use, such as structures, enums and type aliases, through those files, and repeats them in each generated file that needs them; TypeScript's structural typing makes the copies interchangeable. Like the macros, it is strict: a type it can't represent, can't find or can't infer stops it, with the file, line and column, and then it writes nothing. The macros and the generator read the declarations with the same code, so they never disagree about what a declaration means.

The generator runs in three ways. From the command line, or with the package's command plugin (`swift package sd-cli generate`), it writes each file where its path says, in TypeScript or JavaScript; the files are then committed with the frontend, which may have its own build, such as Vite's. With the build-tool plugin, it runs on every build instead, and its files are added to the target's resources. A build-tool plugin can only write inside its own work directory, and SwiftPM puts the files it generates at the root of the target's resource bundle, so in that case only the file name of each path counts, the language is JavaScript, and the pages that import the generated modules must be at the root of the bundle too, for example with `.process("Web")`. The plugin can't use swift-syntax to find the paths it must declare before the generator runs, so it scans the `@Exposed` attributes itself, and the generator checks that it wrote exactly those files.

With `--watch`, from the command line or the command plugin, the generator keeps running and regenerates the files whenever a Swift file, a directory or a symbolic link among its inputs is created, changed, removed or renamed; the files it writes itself, and any other file, don't wake it. It waits for a burst of changes to settle, prints the time and what it wrote or the errors it found, and stops with Ctrl+C or `SIGTERM`, with status 0, so that tools that run it alongside a frontend's development server don't take it for a failure. On macOS it learns about changes from FSEvents, which watches each root recursively; on Linux from inotify, which watches each directory alone, so the watcher adds and removes a watch for each directory that it reads, and remembers the symbolic links that it followed, because inotify doesn't say that a removed entry was one. Where they're unavailable, as in the sandbox of a SwiftPM plugin on macOS or when Linux's watches run out, and on Windows until it has its own notifications, it compares modification dates twice a second.

### 3.7 Testing a window: `TestPage`

A window's logic lives in Swift, but its `@Exposed` API is half of a bridge contract whose other half runs in a webview: `@Tell` state sent to the page, `@Invocable` methods called by the page, and `@Ask` questions answered by the page. Calling Swift methods directly in unit tests bypasses that contract, while webview-based tests require a graphical session.

The optional `SwiftDuetTesting` module tests the bridge contract headlessly with `swift test`. A `TestPage` stands in for `be.js` on an unattached window: it sends `hello`, receives `@Tell` state, invokes `@Invocable` methods, and answers `@Ask` questions over the real JSON bridge. Everything a test observes has been encoded, decoded and validated exactly as a real page's traffic is:

```swift
@MainActor @Test func buyingWithoutCreditFails() throws {
    let page = try TestPage(for: VendingMachine())
    #expect(try page.state.credit == 0)
    #expect(throws: BeError(type: "PurchaseError", message: "notEnoughMoney")) {
        try page.invoke.buy(.cola)
    }
}
```

#### Generated typed members

The members of `state`, `history`, `invoke`, `answer` and `question` use each window's Swift names, parameter labels and types so the compiler type-checks every test.

These members cannot be synthesised by the `@Exposed` macro: generic code in `TestPage<W>` can only access members declared on `W`'s constraint (`Window`), and Swift macros cannot generate extensions on external types like `TestPage`. Instead, `sd-cli generate --emit swift` reuses the same syntax parser as the macros and TypeScript emitter to generate constrained extensions for each `@Exposed` window—for example:

```swift
extension TestPage.Invocations where W: VendingMachine { ... }
```

Because the extensions are constrained with `W: WindowClass`, subclasses automatically inherit their superclasses' members via Swift's standard overload resolution, with more specific extensions taking precedence.

The `SwiftDuetTestPagePlugin` build-tool plugin runs this generator for the test target, scanning both the test target and its local package dependencies (importing the latter with `@testable import`). All generated code lives strictly inside the test target and never enters the application's debug or release builds. Nested types are emitted with their enclosing qualifiers (such as `EditorWindow.Mode`), while external types (such as `Foundation.Date`) are emitted as written alongside the window file's imports. Private or `fileprivate` types referenced in exposed members fail generation with an error because the test target cannot name them; private or generic windows are skipped.

#### Runtime behaviour and scope

- **Invocations (`invoke`)**: Because `@Invocable` methods are synchronous, the invocation returns immediately with its reply, and any `@Tell` updates emitted during the call have already arrived. Thrown Swift errors surface as `BeError` with the same `type` and `message` sent to JavaScript.
- **Asynchronous state (`wait(until:)`)**: Work started by the window in a `Task` can be awaited with `wait(until:)`, which evaluates a predicate against `state` immediately and again on every incoming message until it succeeds or times out.
- **Questions (`answer`, `question`)**: An `@Ask` question is dispatched to a handler registered on `answer` (mirroring `be.answer`), or captured by a `TestQuestion` reserved beforehand via `question`. Reserving a `TestQuestion` before triggering the window action avoids race conditions with background tasks and lets the test inspect arguments, answer on demand, inject an error, or trigger an immediate `AskError.timeout` via `expire()` (calling `expire()` on a timeout-less question records a test issue, as it would never expire in production). Unhandled questions fail with `AskError.noAnswer`, matching `be.js`.
- **Page lifecycle**: `reload()`, `failNavigation()` and `disconnect()` mirror real webview navigation and window closure for pending questions and state resynchronisation. Native UI operations that require `Desktop.shared` or a native window—such as `show()`, `close()` and dialogs—are outside `TestPage`'s scope.

#### Programming errors and debug-only compilation

In normal debug builds, SwiftDuet programming errors trap immediately (section 4.6), which would abort an entire test run. Once a `TestPage` is initialised, SwiftDuet routes programming errors to `ProgrammingErrors.reporter`, which records them as swift-testing issues (`Issue.record`) on the failing test and continues along the release-build fallback path.

Both `SwiftDuetTesting` and its hooks inside `SwiftDuet` (`TestingConnection`, question expiry, and `ProgrammingErrors.reporter`) are compiled only under `#if DEBUG` (the default for `swift test`). In release builds, `SwiftDuetTesting` compiles as an empty module with a compiler warning, ensuring no test support code ships in distributed applications.

## 4. How it works inside

### 4.1 Serving the frontend

SwiftDuet serves every page but an `ExternalPage` and a `WebSitePage` itself, through a custom URL scheme, at the origin `be://be.localhost` (on Windows, `https://be.localhost`). A custom origin avoids the restrictions of `file://`, where ES modules and `fetch()` misbehave and the origin is null, and it gives the frontend a stable origin of its own. The host ends in `.localhost` rather than `LocalPage`, because `LocalPage` belongs to mDNS and a real URL that escaped could reach the local network; `.localhost` never leaves the machine.

A `LocalPage` serves the whole directory of its index file, with the right MIME types, and refuses any path that tries to leave it, whether with `..`, an encoding of it, or a symbolic link. On Windows, it also refuses the names that the system doesn't take as they're written, such as those with a backslash or a colon, and those of devices, and the links are resolved by the system (`GetFinalPathNameByHandleW`) rather than by Foundation, whose resolution turns a path on the network, or on a mapped drive, into one that doesn't exist. Because the origin differs between platforms, the frontend uses relative paths.

Every page that SwiftDuet serves answers its requests through `Page`'s one method, whether it's one of SwiftDuet's own or the application's, under the same rules. A `LocalPage` reads its files away from the main actor, and keeps the one it read last open until a request asks for another, so that the many requests of a video for its parts don't open the file each time.

A cassette carries the files of one or more pages inside the executable. `sd-cli cassette pack` writes a directory into a `.cassette` file, and a C file beside it that embeds the file with C23's `#embed` and registers it, under its name, from a constructor that runs before `main`. Both live in a C target of the application's package, which the command plugin fills (`swift package --allow-writing-to-package-directory sd-cli cassette`). The C compiler copies the bytes into the executable's data without reading them as code, so a cassette of hundreds of mebibytes is embedded in seconds, the same way on every platform; Swift would take minutes or more over an array or a string of that size. `Cassette.embedded(_:)` finds a cassette by its name in the registry, a small C target, and reads it in place, without copying it. SwiftPM 6.4 doesn't compile C files that a build-tool plugin generates, so the cassettes are packed again by hand, or by the frontend's own build, whenever the page changes; the C file changes only with the cassette's name, and the compiler's dependencies make the build follow the cassette.

The format, specified in [Cassette.md](Cassette.md), is made of TLV records, big-endian: a `u16` tag, whose bits say whether the length is a `u16` or a `u64` and whether a reader that doesn't know the record must refuse the cassette, a length and a value. A cassette is three or four records: a header (the magic `CASSETTE`, the version and the table's length), an optional dictionary, a table with an entry for each file (its path, MIME type, method, offset, lengths and CRC-32), sorted by the paths' bytes, and the data, the files' content, from whose start the offsets count. Nothing depends on the time, so packing the same files gives the same bytes. Each file is stored as it is or as one LZ4 block, compressed at LZ4's highest level, since decompression is as fast at every level; the blocks may refer to a single dictionary of up to 64 KiB, made of the starts of the files, since a page's files are many and small, and kept only when it saves more than its length. Files of types that are already compressed (PNG, JPEG, WOFF2, audio, video), those longer than 16 MiB, and those that LZ4 wouldn't shorten are stored, so media are served a part at a time without copies. LZ4 is Yann Collet's library, 1.11.1, its block format and high-compression compressor, unchanged, from SwiftDuet's fork, [SwiftDuet/lz4](https://github.com/SwiftDuet/lz4), which adds a Swift package with an `LZ4` module. A reader refuses the methods it doesn't know. The paths are relative, in Unicode's normalisation form C, without `.` or `..`; the MIME types are recorded at packing, from the extension, with the same table as `LocalPage`'s, kept in the `MIMETypes` target that both use. `pack` leaves a cassette that already holds the files as it is, so that neither the cassette nor the executable is made again when nothing changed; `--force` writes it anyway. It packs again at the first difference, checked in this order, from the cheapest: a new file, a removed file, a file whose length differs, by the file system, a file whose MIME type differs, and a file whose CRC-32 differs, read one at a time; when the paths, the lengths or the MIME types already differ, no file is read. A reader doesn't check the CRC-32s, which are there for `pack` to compare files: checking them at launch would mean reading every file, and checking a compressed file's each time it's decompressed would take longer than decompressing it; `unpack` checks them. A cassette's table is read whole when it's opened: a damaged one is refused then, rather than answered wrongly later. A `CassettePage` serves the directory of its index file within the cassette under `LocalPage`'s rules: 403 for a path that leaves it, 404 for a missing file, 500 for a compressed file whose block can't be decompressed, and parts of at most 1 MiB. It answers away from the main actor, with `@concurrent`, so the files that a page asks for at once are decompressed in parallel.

Audio and video ask for their content a part at a time, with the `Range` header, to start playing early and to seek. Only a `GET` has a range, as HTTP says. A `LocalPage` answers them with `206 Partial Content`, reading only the part that it sends from the file, of at most 1 MiB even when more is asked for: the media ask for the rest with other requests, so a long video is never in memory whole. A `HEAD` reads nothing, so it gets no `Content-Length`. A `LiteralPage` answers ranges with parts of its HTML. On Linux, WebKitGTK plays audio and video only from `blob`, `data`, `file`, `http` and `https` URLs, so the media of a page that SwiftDuet serves don't play there yet ([Decisions.md](Decisions.md#open-questions-and-future-work)).

A page of the application's own starts at the root, and answers each request, as a web server would. SwiftDuet keeps its own rules around it: only `GET` and `HEAD` requests to its origin reach the page, a `HEAD` is answered without the body, and SwiftDuet adds the headers, the `Content-Security-Policy` among them. Its source may be expensive to read, so the page is the one that knows what to read, and reads no more than the request wants. The request says whether it's a `HEAD`, which the page may answer without reading, and the range it asks for, already read from the header. The page answers a range with a part, which starts where the range does and may stop before its end, or with `416`; SwiftDuet only writes the `Content-Range` that it says, after checking it. A page that answers a range with the whole content, or a request without one with a part, has made a programming error. The page answers asynchronously, so a slow source doesn't hold up the interface. While a page works on a request, its task is cancelled if the webview stops the request, if the window loads another page or if it closes, and its answer is then never sent. On macOS that matters, because WebKit raises an exception when a request it stopped receives anything. A page that throws, a status that can't be sent here (such as a redirection), and an answer that doesn't fit the request's range, give the page a 500.

### 4.2 The bridge

Both directions travel over each webview's native message channel, as JSON. JavaScript always sends JSON *text*, never objects, because the automatic conversion of objects confuses Booleans with numbers and would defeat strict typing.

The protocol rests on one rule: **everything that goes to the page travels over a single channel, in order.** State changes, replies to invocations and questions all share it. So when an invocation's reply arrives, the state it changed has already arrived; and when a question arrives, the page already has the latest state. A platform's own reply mechanism, such as macOS's `WKScriptMessageHandlerWithReply`, is not used, because it would be a second channel with no ordering guarantee, and the protocol must be the same on every platform.

A page starts by saying `hello`, and Swift answers with all the state. This single handshake covers the first load, reloads and re-attaching; until it arrives, state changes are not sent, because the answer to `hello` will carry them. Invocations and questions carry identifiers, each from its own sequence, so that answers find their way back.

### 4.3 The runtime in the page

SwiftDuet injects a small script, `be.js`, at the start of every page and only into the main frame. It creates the global `be` object, which is everything the frontend sees of SwiftDuet: `be.ready`, `be.state`, `be.listen`, `be.invoke` and `be.answer`. The state it exposes is frozen and read-only; assigning to it throws. The code that `sd-cli generate` writes (section 3.6) is a typed layer over this object.

`be.js` also turns the page's drag regions into window drags. Pressing an element marked with `data-be-drag` sends a `drag` message with the number of clicks, and the platform starts moving the window, or, for a double click, does what double-clicking a title bar does. Controls inside a region (links, buttons, fields, labels and editable content) and elements marked `data-be-drag="false"` keep their clicks. WKWebView ignores CSS's `app-region`, so an attribute it is, the same on every platform. On macOS, the drag uses the mouse event that AppKit is still handling when the message arrives, and nothing happens unless that event is a real press in the window, so a script can't move the window on its own; a double click zooms the window, whatever System Settings says for title bars, because that choice is a setting of the system that only `UserDefaults` reads, which the reasons of SwiftDuet's privacy manifest don't cover. On Windows, the press becomes one of the title bar's, which starts the system's own drag, and nothing happens unless the mouse's button is pressed over the window.

In a window that accepts file drops, `be.js` uses `document.elementFromPoint` to find the nearest ancestor marked with `data-be-drop` and moves `data-be-drop-active` to it.

- **On macOS and Linux**, Swift intercepts drags carrying files or an image before the web engine sees them. Swift sends `fileDrag` with the pointer coordinates while the drag moves, and `fileDrag` without coordinates when it leaves. On drop, Swift holds the files or image and sends `fileDrop` with an identifier and the drop point. `be.js` replies with a `drop` message naming the zone (or `null`), after which Swift delivers the payload to the window or discards it. A page navigation discards any pending drop as well.
- **On Windows**, the page still receives HTML5 drag events. `be.js` listens to `dragenter`, `dragover`, `dragleave` and `drop` in the capture phase for external drags whose data contains only `Files` (it tracks `dragstart` and `dragend` so drags starting inside the page stay with the page). It prevents the web engine from opening the dropped files, sets `dropEffect` to indicate whether the pointer is over a zone, and on drop sends a `drop` message with the zone name, a batch number and the file count, passing the dropped `File` objects through the channel's `postFiles` (WebView2's `postMessageWithAdditionalObjects`). `be.js` retains the batch's `File` objects so Swift can request bytes with `fileData` for any file whose path was omitted (such as an in-memory image from a browser); `be.js` reads it with `FileReader` and replies in Base64 with its MIME type.

The channel sets `postFiles` to `null` on macOS, on Linux, and in any window that does not accept file drops, where `be.js` registers no drag listeners.

### 4.4 Containment

The webview shows only the application. Navigation within the application's origin is allowed; navigation to another origin is cancelled, and `http`, `https` and `mailto` URLs are opened in the system's browser or mail client instead. Requests for new windows never create a webview, because windows are created in Swift, and other schemes are ignored, so a page can't launch other applications.

The bridge exists for SwiftDuet's own origin and for that of an `ExternalPage`, on any host: `ExternalPage` is for development, and its server can run on another machine than the application. In release builds, a warning in the log says so. A `WebSitePage` has no bridge at all: another site's page never talks to the backend, and asking it a question is a programming error. `be.js` runs only in the main frame, and messages from frames are ignored. Pages served by SwiftDuet carry a `Content-Security-Policy` header that, by default, lets only the application's own scripts run, because any script on the page can talk to the backend. Downloads and permissions are left to the webview's own behaviour.

An `<input type="file">` shows the system's dialog, as in a browser: the page receives the contents of the files that the user chooses, but never their paths. WebKitGTK and WebView2 show that dialog themselves; on macOS, WebKit leaves it to the application, so SwiftDuet shows it, under the same rules as the window's own dialogs. WebKit doesn't say publicly which types the input accepts, so there the dialog accepts any.

### 4.5 JSON

Values are encoded and decoded with the system's `JSONEncoder` and `JSONDecoder`. Two settings matter. Dates are ISO 8601 strings with milliseconds, which is what JavaScript's `JSON.stringify` produces and what the system's `.iso8601` strategy loses. And `NaN` and infinities, which don't exist in JSON, are programming errors.

### 4.6 Errors

SwiftDuet tells three kinds of error apart. **Programming errors** are mistakes in the code, such as an unknown method, an argument of the wrong type, or a question asked without a bridge: they fail fast. **Business errors** are thrown by an `@Invocable` method, such as "file not found", and reject the page's `Promise` with a `BeError`. **Messages from untrusted origins** are ignored and logged: they are not mistakes but attempts.

In release builds, a programming error doesn't stop the application, but it doesn't vanish either: an invalid invocation gets a `ProtocolError` reply, so the page's `Promise` doesn't hang; a failed question throws `AskError.protocolError`, so the caller can carry on; and a value that can't be represented isn't sent. Any script on the page can send messages, including third-party libraries, so the scripts an application includes are its developer's responsibility.

**The log** uses `SDLogger`, which SwiftDuet exposes to applications and uses for its own diagnostics under subsystem `SwiftDuet` and category `Framework`. Each logger pairs a subsystem and category with `swift-log`'s seven severity levels (`trace` through `critical`) and writes to one or more configured sinks: the console (the default), a file, an in-memory array, or any combination. The console backend is chosen at build time in priority order: on Apple platforms, Apple's unified system log (`os.Logger`, visible in Console, Xcode, and `log stream`); elsewhere, `swift-log` when the optional `WithAppleSwiftLog` package trait is enabled (configured via `LoggingSystem.bootstrap(_:)`); otherwise, standard output. Standard output is written asynchronously on a dedicated serial queue in submission order so callers never block on I/O. File sinks append formatted lines (creating missing parent directories and sharing one serial queue per standardized file path) with the same buffering and ordering guarantees, emitting a single warning to standard output if a file cannot be opened or written. In-memory array sinks (`SDLoggerLogArray`) are the exception: they append synchronously on the calling thread so automated tests can inspect entries immediately. Buffered queues hold up to 10,000 non-critical entries, dropping and counting overflow until the next flush; `critical` messages are never dropped and flush synchronously before returning, and remaining buffered messages flush on process exit. Messages below a logger's `minimumLevel` (`debug` in debug builds, `info` in release builds by default) are short-circuited before evaluation, and all logged text is public without privacy redaction.

### 4.7 Platforms

The code is divided into a platform-neutral core and one directory per platform "world", in `Platforms`:

| Directory | Contents |
|---|---|
| `Application` | `Desktop`, `DesktopDelegate`, `Window`, `WindowConfiguration`, `WindowShape` and `ShapePath`, `WebProcessGroup`, `FileDialog`, `PrintDialog`, `ModalDialog`, `UserSettings` and Linux's JSON file of them, `Clipboard`, `MenuBar`, `Menu`, `MenuItem`, `KeyboardShortcut`, `StatusItem`, `StatusItemIcon`, `Page`, `Size`, `Point`, `Rect` and `EdgeInsets` |
| `Bridge` | the protocol, the exposure tables, questions and `be.js` |
| `Serving` | origins, `LocalPage`, `LiteralPage`, `ExternalPage` and `WebSitePage`, the file server's rules, the `Range` header, MIME types and the navigation policy |
| `../MIMETypes` | the MIME types of file name extensions, a target of its own, shared with `sd-cli cassette` |
| `JSON`, `Support` | JSON settings and programming errors |
| `Logging` | `SDLogger`, its severity levels and `SDLoggerSink`s, and the asynchronous line printer for standard output and files |
| `Platforms/AppKit` | `PlatformApplication`, `NativeWindow` and the `WindowShaper` that cuts it to its shape, `NativeFileDialog`, `NativePrintDialog`, `NativeModalDialog`, `NativeStatusItem`, `NativeClipboard`, the menu bars, the user's settings in the user defaults, the secrets in the keychain, the views of AppKit above the page (`Window+AppKitSpecific.swift`, public, and the page's container), and what the core reads from a configuration and about the standard menu items, for macOS |
| `Platforms/AppleWK` | `AppleWebView`, `PrintWebView` and the scheme handler, for WebKit on Apple platforms |
| `Platforms/Win32` | `PlatformApplication`, `NativeWindow`, `NativeFileDialog`, `NativePrintDialog`, `NativeModalDialog`, `NativeStatusItem`, `NativeClipboard`, the user's settings in the registry, the secrets in the Credential Manager, the native views above the page (`Win32Overlay` and `Window+Win32Specific.swift`, public), and what the core reads from a configuration and about the standard menu items, for Windows |
| `Platforms/WebView2` | `WebView2`, `PrintWebView2` and the answers to the pages' requests, for WebView2 on Windows |
| `Platforms/GTK` | `GTKThread`, `PlatformApplication`, `NativeWindow` and `GTKWindow`, `NativeFileDialog`, `NativePrintDialog`, `NativeModalDialog` and `GTKModalDialog`, `NativeStatusItem`, which doesn't show the item yet, `NativeClipboard`, where the file of the user's settings is, the secrets in the Secret Service, the native views above the page (`GTKOverlay` and `Window+GTKSpecific.swift`, public), the settings of the process that only Linux has (`Desktop+GTKSpecific.swift`, public), and what the core reads from a configuration and about the standard menu items, for Linux |
| `Platforms/WebKitGTK` | `WebKitGTKWebView` and `WebKitView`, the requests to SwiftDuet's scheme and their answers, for WebKitGTK on Linux |

Three more targets sit beside the framework: `SwiftDuetSyntax`, the rules for reading the declarations of `@Exposed`, `@Tell`, `@Invocable` and `@Ask`, shared by the macros and the generator; `SwiftDuetGenerator`, the generator; and `sd-cli`, in `Sources/SwiftDuetCLI`, SwiftDuet's command line, whose subcommands `generate`, `cassette` and `bundle` run the generator, the cassettes' packer and the bundler. Two plugins in `Plugins` run it: `SwiftDuetGenPlugin`, a build-tool plugin, and `SwiftDuetCommand`, a command plugin, whose verb is `sd-cli`. Another target exists only on Windows: `WindowsLayer`, in C, which SwiftDuet's Windows directories use, and which uses the system. On Linux, `CGTK` is a system library target, which gives Swift the C headers of GTK 4 and WebKitGTK through `pkg-config`.

The core never imports AppKit or WebKit. A port provides its own `PlatformApplication`, the application object and its event loop, its own `NativeWindow`, the window and its webview, its own `NativeFileDialog`, `NativePrintDialog`, `NativeStatusItem` and `NativeClipboard`, the stores of the user's settings and of the secrets, and the properties through which the core reads a `WindowConfiguration` and learns which standard menu items the platform has, with their shortcuts, with the same internal interface, in directories of its own, such as `Platforms/Win32` for Windows or `Platforms/GTK` for Linux. The package's manifest leaves out the directories and the targets of the platforms other than the one it is built on, which is the one it is built for: SwiftDuet isn't cross-compiled. What a port declares is internal, except its extension of `Window` with the native views above the page, whose methods take the platform's own types: macOS's, `Window+AppKitSpecific.swift` in `Platforms/AppKit`, Windows's, `Window+Win32Specific.swift` in `Platforms/Win32`, with its `Win32Overlay`, and Linux's, `Window+GTKSpecific.swift` in `Platforms/GTK`, with its `GTKOverlay`.

Three lessons from macOS are worth keeping in mind when porting. Termination asks the windows and the delegate first, and only then tells the platform to terminate: on AppKit, waiting for the answer inside the platform's own termination call would deadlock when termination starts inside a main-actor task. For the same reason, a file or print dialog is shown and waited for without a nested event loop, such as that of AppKit's `runModal()` or `NSPrintOperation`'s `run()`, which wouldn't run other main-actor tasks while the dialog is open. AppKit may still end a print operation on a thread of its own, so its answer is passed to the main actor. And outside Apple's platforms, the native event loop doesn't run the main actor, a problem described in [Decisions.md](Decisions.md#linux-and-windows-the-event-loop).

**Windows** has a layer below SwiftDuet. `WindowsLayer` is in C, the language of the headers of Win32 and WebView2, which only its own files include. It isn't a list of the system's functions: it has a few objects, which are windows with their menu bars, webviews, status items with their menus, file and print dialogs, and the clipboard, and the mechanics of each. It also reads and writes the values of a key of `HKEY_CURRENT_USER`, on the calling thread, for the user's settings; which type of the registry's keeps which `UserSetting` is decided in SwiftDuet. What they're for stays in SwiftDuet: when a window closes, what a page may open, what is served. `Platforms/Win32` and `Platforms/WebView2` use it directly: each native object, such as `NativeWindow` or `WebView2`, holds the layer's, and turns what it passes into SwiftDuet's types; the layer's handlers are functions of their files, which pass the events on to the main actor. The layer links the system's libraries and uses only documented functions.

**The windows' thread** is the layer's own. Win32's windows belong to the thread that creates them, which must handle their messages, and some of the system's calls handle messages in a loop of their own until the user finishes: moving or resizing a window, or a dialog. On the main thread, they would stop the main actor. So the windows, the webviews and the dialogs are all on the windows' thread, and the main one runs only the main actor, with Foundation's `RunLoop`. A function of the layer leaves its work to the windows' thread, with a queue and a posted message, and waits only for what it answers; what was asked before is done before. Events go the other way, as main-actor tasks, so they arrive in order, a moment after they happen: `didResize(to:)`, for example, comes after the code that sets `size`. The windows' thread never waits for the main one, which may be waiting for it. WebView2 asks whether a navigation is allowed and waits for the answer, so that one is worked out on the windows' thread, from a copy of the page's origin. A request of a page is answered later, with WebView2's deferrals.

**A window** is a Win32 window of the ordinary kind. SwiftDuet measures in points and Win32 in pixels, so the process declares itself aware of each screen's scale, and the layer converts between the two with the scale of the window's screen. What Win32 calls an owner is the configuration's: an owned window stays above its owner, and hides while its owner is minimised. An application's tool window has none of its own, so the layer gives it the window activated last among the others that are shown and aren't tool windows, and another whenever one of them is activated, with `SetWindowLongPtrW` and `GWLP_HWNDPARENT`, which that function's reference documents as setting a new owner. The system destroys owned windows with their owner, so before a window is destroyed, the layer gives the tool windows that follow it to the window activated last among the rest, preferring one that isn't minimised. A tool window hides while its owner is minimised, and shows again when the owner is restored or another window is activated, as owned windows do. A window that the user can't close has its close button disabled, or no buttons if it was the only one. A window without a frame keeps its title bar as far as Win32 knows, so that the system animates it and arranges it as any other, but its content area covers the whole window. The user resizes it by its edges, a window of their own in front of the webview, because the webview's windows take the mouse. A window's icon is read from the `.ico` file of its configuration, or drawn from the bytes of a PNG image that the layer keeps (decoded and scaled by the Windows Imaging Component, which also keeps the image's proportions), in the sizes that its screen needs, and given to the window with `WM_SETICON`; the layer owns the icons and destroys them with the window. A transparent window tells the system's compositor to use what is drawn in it as it is, with its transparency, and the webview not to draw a background. The webview's windows belong to another process, so the mouse's messages don't reach the window around them, and the layer follows the mouse as raw input instead. A window asks for the user's attention with `FlashWindowEx`, until it comes to the foreground; an owned window, which has no button in the taskbar, flashes the button of the owner at the top of its owners, and stops it when the window itself is activated or destroyed.

**Native views above the page**, on Windows, are windows of Win32's in front of WebView2's, children of the same window. A child whose parent belongs to another thread ties the two threads' input together, and each would wait for the other: the main thread waits for the windows' thread, which would send messages to a window of the main one's. So an application doesn't give SwiftDuet a window: a `Win32Overlay` has a host, a window that the layer creates on the windows' thread, and a closure of the application's fills it there, with controls, or with a library that draws in a window that it's given, as video players and Direct3D do. Another closure receives the host's messages, such as `WM_SIZE` and the controls' `WM_NOTIFY`. The host lasts as long as the overlay: when the overlay is removed, or its window closes, the host goes to the hub, with what is in it, and comes back with `SetParent` when the overlay is added again. The layer keeps a window's overlays in their order, above the webview, whose own window appears later, and below the edges of a window without a frame; gives them their places again when the screen's scale changes; and gives the keyboard back to the control that had it when the window is active again. A child window is opaque, so the page can't draw over an overlay.

**Dropped files and images**, on Windows, reach the page through standard HTML5 drag and drop. `be.js` posts the files dropped on a drop zone with `postMessageWithAdditionalObjects` (section 4.3). In `WebMessageReceived`, the C layer queries `ICoreWebView2WebMessageReceivedEventArgs2` and forwards the path of each additional object in order—leaving it empty if the object is not an `ICoreWebView2File` or has no path (as with an image dragged from a browser, which Chromium keeps in memory). The bridge passes entries with paths to `didDropFiles(_:on:)`, and requests the bytes of the remaining entries from the page; any that are images reach `didDropImage(_:type:on:)`. SwiftDuet does not replace WebView2's `IDropTarget`, because doing so would break HTML5 drag and drop for every page. If the WebView2 Runtime lacks additional-object support or refuses the files with an exception, the layer sends the `drop` message alone, and the bridge requests bytes for every file from the page.

**Menu bars** are Win32's `HMENU`s, which the layer makes on the windows' thread from the items in order, each menu followed by its items, with the shortcut after a tab, in the names that the keyboard's layout gives the keys. While one of its menus is open, a window's new menu bar waits for it to close, and a menu bar that comes or goes keeps the content area's size. The page's keys don't reach the window, because the webview's windows belong to another process. WebView2 reports them before the page, with `AcceleratorKeyPressed`: the layer chooses the item whose shortcut the key is, and opens the menu bar with Alt, F10 and the mnemonics, as the window's own messages would, and then the page doesn't receive the key. The thread's message loop does the same with the keys that reach the window itself. The shortcuts of the editing items are left to WebView2. Choosing one of them with the mouse gives the page its key with its edit command, through the DevTools protocol's `Input.dispatchKeyEvent`, which can paste, unlike a script.

**File dialogs** are COM objects, `IFileOpenDialog` and `IFileSaveDialog`, and showing one is a call that handles messages until the user closes it. Dialogs open at the same time, over different windows, end in the reverse order in which they were shown. A window that closes while its dialog is open dismisses it, and is destroyed when the dialog ends.

**Printing** has a dialog and a webview. The dialog is `PrintDlgEx`, shown like a file dialog, which starts with the default printer's settings in the orientation asked for; what the user chose is read from its `DEVNAMES` and `DEVMODE`, and the size of the paper from a device context of the printer, with `GetDeviceCaps`. A window has one webview at most, so the document is loaded by a webview in a window of its own that is never shown, served like a page, and WebView2's `Print` prints it with `ICoreWebView2PrintSettings2` made from the user's choice. WebView2's own dialogs aren't used: `ShowPrintUI` doesn't say whether the user printed, and its preview would be drawn in the hidden webview.

**The clipboard** is opened by the hub, the layer's window that receives the messages about its work, on the windows' thread, which tries again for a moment while another application holds it. A read waits for the thread, outside the main actor; a write is left to it, in order with the reads, and its content is made before the clipboard is opened, so that content that can't be made leaves it as it was. Text is `CF_UNICODETEXT`, and files are `CF_HDROP`, written with `Preferred DropEffect` as a copy, so that Explorer copies them. An image is read from the format that applications register as `PNG`, or from a bitmap, `CF_DIBV5` or `CF_DIB`, and written in both, the bitmap of 32 bits with an alpha channel that isn't premultiplied, for the applications that don't read PNG, such as Paint. The Windows Imaging Component converts between them; a bitmap of 32 bits whose alpha channel is all zero, as many applications write them, is taken as opaque.

**WebView2** is made of COM objects too. The layer carries Microsoft's header, `WebView2.h`, unchanged, and the static library of its loader, which finds the browser; a `#pragma` in the code tells the linker where the library is. If the browser can't be created, usually because the WebView2 Runtime isn't installed, no window would ever show anything, so the user is told, and the application terminates with a failure, without asking its windows. Webviews are created asynchronously, so a page to load waits for its webview. Pages are served by answering the requests to `https://be.localhost`, without a scheme of SwiftDuet's own. Scripts injected by WebView2 run in every frame, so `be.js` leaves at once where it isn't the main one. A navigation to a section of the same page isn't a new page: only a new document makes the bridge wait for `hello`. Each page loaded has a number, which its events carry, so those that arrive after another page took its place are ignored.

**Linux** has no layer below SwiftDuet: GTK's API is in C, which Swift reads through `CGTK`, and SwiftDuet calls it directly, from objects of its own that live on GTK's thread, `GTKWindow` and `WebKitView`. Each has a counterpart on the main actor, `NativeWindow` and `WebKitGTKWebView`, which is what the core sees. Only the directories `Platforms/GTK` and `Platforms/WebKitGTK` import `CGTK`.

**GTK's thread** is SwiftDuet's own, `GTKThread`, as the windows' thread is on Windows. GTK and WebKitGTK must always be used from the thread that initialised them, and the main actor doesn't promise one: where Dispatch's `dispatchMain()` runs the main queue, as when tests run, any of Dispatch's threads may run it, and WebKit and GTK's graphics contexts don't survive a change of thread. So the thread initialises GTK, with a `GtkApplication` that it registers at once, and runs GLib's main loop; before, it gives GLib the executable's name as the program's, unless the application gave one, because GTK 4 doesn't take it from the command line, and GTK gives it to the windows as their class on X11 and their `app_id` on Wayland, which desktops match with the `.desktop` file's `StartupWMClass`. The main one runs only the main actor, with Foundation's `RunLoop`. While it runs, `SIGTERM` is a request to terminate, received by a Dispatch source on the main queue, and the arguments of the command line are given to the delegate's `open(urls:)` before it's told that launching finished. The main actor leaves work to the thread, in order, through one GLib source, and waits only for what it needs answered, such as the window's size; the thread never waits for the main actor, and sends its events to it as main-actor tasks, so they arrive in order, a moment after they happen. The closures that run on GTK's thread are `@Sendable`, so they aren't isolated to the main actor even when they're written in its code.

**Transparent huge pages** make an application with a webview take more memory than it uses, where the system's policy for them is `always`: the kernel may back an area of which only a few kilobytes are used with a page of 2 MB. SwiftDuet leaves the policy alone, and an application that prefers to take less memory calls `Desktop.Linux.disableTransparentHugePages()`, which calls `prctl` with `PR_SET_THP_DISABLE`, through a function of `CGTK`'s because Swift can't call a variadic one. The processes started afterwards, WebKit's included, inherit it. It's static, in an enum without cases, so that it can be called before `Desktop.shared`, whose creation initialises GTK.

**A window** is a `GtkApplicationWindow`, realised at once so that its surface and title bar exist before it's shown. GTK 4 doesn't let applications know or choose where their windows are, on Wayland or on X11, so a window has no position, and the core's placement only decides its size. Its size is set through its default size, which includes the title bar that GTK draws, and a window on the screen takes it only when its surface is presented again with its layout, as GTK does when the window's decorations change; a size that the compositor sends meanwhile replaces it, so it's asked for again, a few times at most. On X11, the size given to a hidden window can arrive after one asked for later, once the window is shown, so the first layout after it's shown is checked in the same way, unless the window is maximised, full screen or tiled. The size of the content area is the webview's, and changes are reported after a frame is painted. GTK 4 has no maximum size, so `maximumSize(_:)` bounds only what the code does. What GTK calls a transient parent is the configuration's owner, which GTK keeps the window above; an application's tool window is transient for the window activated last among the others, and changes parent as the user moves between windows. Minimising, maximising and full screen come from the window's state, the mouse from a motion controller on the webview. A hidden window isn't laid out, so its page has no size until the window is first shown.

**Native views above the page**, on Linux, are widgets of GTK's above the webview, children of the `GtkOverlay` that holds the column of the menu bar and the webview. GTK draws a window, the webview included, in one surface, so a widget above the page is drawn over it, without the hole that a child window could leave on Windows, and draws nothing where it has nothing to draw. GTK works only on its thread, as Win32's windows do on theirs, so an application doesn't give SwiftDuet a widget: a `GTKOverlay` has a host, a vertical `GtkBox` that SwiftDuet makes on GTK's thread, and a closure of the application's fills it there; another, given to `perform(_:)`, changes it later. SwiftDuet's module of GTK, `CGTK`, is internal, so the host is an `OpaquePointer`, and an application calls GTK through a system library target of its own, under another name, over the same headers, which builds beside `CGTK`. The host lasts as long as the overlay, with a reference of its own: when the overlay is removed, or its window closes, it's taken out of the `GtkOverlay`, with what is in it, and put back when the overlay is added again. The `GtkOverlay`'s `get-child-position` signal places each host at its frame, from the webview's corner, so that a host takes the clicks within its frame and the page the others; GTK never makes a widget smaller than it needs, so a host is never smaller than its widgets. A host is invisible while its frame is empty or it's hidden. The layer of a modal dialog stays above the hosts, which, like the column, receive none of the user's clicks and keys while it's shown; a host that had the keyboard when it's removed or hidden gives it back to the webview.

**Dropped files and images**, on Linux, are intercepted by a `GtkDropTargetAsync` (configured for the copy action) that `GTKWindow` attaches to the webview in the capture phase. Because GTK propagates drag-and-drop events through `gtk_propagate_event`, this target sees drags before WebKitGTK's own bubble-phase `GtkDropTargetAsync`. In its `accept` signal, it accepts only drags from another application (`gdk_drop_get_drag` is `NULL`) that offer either a file list (such as `text/uri-list`) or an image—meaning an `image/` MIME type, or `application/octet-stream` (used by Chromium for image bytes alongside `XdndDirectSave0`, which GTK 4 cannot save). All other drags are rejected and pass through to WebKitGTK and the page. The `drag-enter`, `drag-motion` and `drag-leave` signals report the pointer position in CSS pixels to Swift. On drop, the target reads the file list and keeps local files (as paths, or as URIs when a file has no local path). If no files are found—for example, when dragging a link whose `text/uri-list` is a web address—it reads the image asynchronously with `gdk_drop_read_async` and `g_output_stream_splice_async` into a `GMemoryOutputStream`, avoiding any blocking on GTK's thread. For `application/octet-stream`, the MIME type is inferred from the leading magic bytes (PNG, JPEG, GIF, WebP or BMP), and unrecognised data is ignored. Because GTK's thread never waits for Swift, the target always offers the copy action, and anything dropped before the page has sent `hello` is discarded.

**WebKitGTK** serves SwiftDuet's scheme, `be`, through one function for every webview of WebKit's default context, which passes each request to the webview that made it; the scheme is registered as secure and as one that allows cross-origin requests, before the first page loads. Its messages from a page don't say which frame sent them, and every frame can reach the handlers that the page can, so the handler of SwiftDuet's messages exists only in a script world of SwiftDuet's own: a script of that world in the main frame passes on what `be.js` sends it through an event of the document, which a frame of another origin can't reach. WebKit doesn't say in which order it runs the scripts of different worlds, so `be.js` keeps its messages until that script says it's there. Swift's messages reach the page with `webkit_web_view_call_async_javascript_function`. WebKit's navigation decisions don't say which frame navigates either: a link or a form that leads to another origin is taken for the main frame's, and opened in the system, while any other navigation to another origin is allowed until its response arrives, which says whether it's the main frame's page, and then cancelled if it is. Each page loaded has a number, which the webview's events carry, so those that arrive after another page took its place are ignored. A menu bar is a `GtkPopoverMenuBar` above the webview, made from a `GMenu`, whose items are actions of the window; the shortcuts that reach the menu first are a `GtkShortcutController` of the window, in the phase that comes before the webview, and the editing items are WebKit's editing commands, whose keys WebKit handles itself. A drag region starts the compositor's move, `gdk_toplevel_begin_move`, from the press of the primary button that the window saw last, if it hasn't been released, and a double click does what the user's `gtk-titlebar-double-click` says. A window's icon is its PNG image, decoded into a `GdkTexture` and given to the desktop with `gdk_toplevel_set_icon_list`. GTK 4 has no button to minimise that a window can leave out, no level that floats, and no request for the user's attention, so the modifiers that ask for them change nothing on Linux. GTK resizes a window only by the edges of the frame it draws, so one without a frame that the user can resize has edges of SwiftDuet's, `GTKResizeEdges`: four invisible strips, 5 points wide, in front of the webview and everything else in the `GtkOverlay`, which show the system's cursors and start the compositor's resize, `gdk_toplevel_begin_resize`, and which hide while the window is maximised or full screen. The port needs GTK 4.14 and WebKitGTK 2.40.

**The clipboard** is GDK's, of the default display, which GTK's thread reads asynchronously, sending the answer to the main actor. What is read depends on what GDK can make of the formats that the clipboard offers: a list of files, from `text/uri-list` and the file managers' formats; a texture, from the images'; or a string. A texture is read back in PNG with `gdk_texture_save_to_png_bytes`, and an image is written as a `GdkTexture`, which GTK offers in the formats it has for textures; files are written as a `GdkFileList`, and `clear()` gives the clipboard no content. On Wayland, an application that doesn't have the keyboard's focus can't read the clipboard. What the application copied leaves the clipboard when it terminates, unless the desktop's clipboard manager keeps it.

## Appendix: reference

### A.1 Public interfaces

```swift
@MainActor public final class Desktop {
    public static let shared: Desktop
    public var delegate: (any DesktopDelegate)?
    public private(set) var windows: [Window]
    public var terminatesAfterLastWindowClosed: Bool   // true by default; tool windows don't count
    public var showsDockIcon: Bool                      // true by default; macOS only
    public var standardTexts: StandardTexts             // the platform's, in English; read when items, menus and dialogs are made
    public var applicationID: String?                   // in reverse DNS; isSingleInstance needs it
    public var urlSchemes: [String]                     // registered by run() on Windows; declared by sd-cli bundle elsewhere
    public private(set) var statusItems: [StatusItem]
    public var userSettings: UserSettings               // configure it first; using it before is a programming error
    public let secrets: Secrets                        // under applicationID; using them without it is a programming error
    public var webProcessGroups: [WebProcessGroup]     // those that have attached windows
    public func attach(_ window: Window)
    public func attach(_ window: Window, in group: WebProcessGroup)   // shares its web process, where it can
    public func makeWebProcessGroup() -> WebProcessGroup
    public func detach(_ window: Window)
    public func attach(_ statusItem: StatusItem)
    public func detach(_ statusItem: StatusItem)
    public func present<Answer>(_ dialog: FileDialog<Answer>) async -> Answer
    public func updateMenuBar()                         // reads the delegate's menuBar again
    public func terminate()
    public func openExternally(_ url: URL)               // in the browser, the mail client or the scheme's application
    public func run() -> Never
}

@MainActor public final class WebProcessGroup {}       // made by Desktop.makeWebProcessGroup()

@MainActor public protocol DesktopDelegate: AnyObject {
    func didFinishLaunching()
    func shouldTerminate() async -> Bool
    func willTerminate()
    func shouldReopen(hasVisibleWindows: Bool) -> Bool
    func open(urls: [URL])
    var isSingleInstance: Bool { get }                  // false; Windows and Linux only
    var menuBar: MenuBar? { get }                       // MenuBar.standard on macOS, nil on Windows
}

@MainActor open class Window {
    public init(title: String = "",
                size: Size? = nil,
                position: WindowPosition = .cascade,
                configuration: WindowConfiguration = .normal)

    public var title: String
    public var size: Size
    public var position: Point?
    public let configuration: WindowConfiguration
    public var contentSecurityPolicy: String?
    public var webViewOpacity: Double                   // 0...1, 1 by default; on Windows hidden below 0.5, opaque above
    public var currentLocation: URL? { get }            // nil until the webview shows a page
    public var isAttached: Bool { get }
    public var isVisible: Bool { get }
    public var isMinimized: Bool { get }               // as the window was last told
    public var isMaximized: Bool { get }

    public func show()
    public func activate()
    public func requestAttention(_ request: AttentionRequest = .informational)   // the window must be attached
    public func cancelAttentionRequest()
    public func hide()
    public func minimize()                              // only a window that is shown and has the button
    public func maximize()                              // only a window that is shown and the user can resize
    public func restore()
    public func close()
    public func present<Answer>(_ dialog: FileDialog<Answer>) async -> Answer
    @discardableResult
    public func present(_ dialog: PrintDialog) async -> PrintOutcome   // the window must be visible
    public func present(_ dialog: ModalDialog) async    // runs the chosen action; the window must be visible
    public func updateMenuBar()                         // reads menuBar again, if the window is attached
    public func updatePage()                            // reads page again, and loads it if it differs
    public func invalidateShape()                       // asks shape(for:) again, if the window is attached

    open var page: any Page { get }                     // a subclass overrides it; otherwise a programming error
    open var menuBar: MenuBar? { get }                  // nil
    open func shape(for size: Size) -> WindowShape      // .rectangle; asked at each size, macOS only for now
    open func didAttach()
    open func didLoad()                          // shows the window by default
    open func didResize(to size: Size)
    open func didMove(to position: Point)
    open func didMinimize()
    open func didMaximize()
    open func didRestore()
    open func didGainFocus()
    open func didLoseFocus()
    open func mouseDidEnter()
    open func mouseDidLeave()
    open func didChangeLocation(to url: URL)
    open func didReachCallback(_ url: URL)              // a WebSitePage's navigation reached its callback
    open func didDropFiles(_ urls: [URL], on zone: String) // files dropped on a data-be-drop zone
    open func didDropImage(_ data: Data, type: String, on zone: String) // an image that isn't a file, dropped there
    open func shouldClose() async -> Bool
    open func didClose()
}

extension Window {                                      // macOS's, in Platforms/AppKit/Window+AppKitSpecific.swift
    public func addOverlay(_ view: NSView)              // above the page; the window must be attached
    public func removeOverlays(where shouldBeRemoved: (NSView) -> Bool = { _ in true })   // never offers the page
}

extension Window {                                      // Windows's, in Platforms/Win32/Window+Win32Specific.swift
    public func addOverlay(_ overlay: Win32Overlay)
    public func removeOverlays(where shouldBeRemoved: (Win32Overlay) -> Bool = { _ in true })
}

public final class Win32Overlay {                       // Windows's, in Platforms/Win32
    public init(                                        // the closures run on the windows' thread
        fill: @escaping @Sendable (HWND) -> Void,       // once, when it's first added
        handleMessage: (@Sendable (HWND, UINT, WPARAM, LPARAM) -> LRESULT?)? = nil
    )
    public var handle: HWND? { get }                    // the host; nil until it's first added
    public var isHidden: Bool
    public func setFrame(x: Double, y: Double, width: Double, height: Double)   // in points, as the page measures
}

extension Desktop {                                     // Linux's, in Platforms/GTK/Desktop+GTKSpecific.swift
    public enum Linux {
        public static func disableTransparentHugePages()   // call it before the first use of Desktop.shared
    }
}

extension Window {                                      // Linux's, in Platforms/GTK/Window+GTKSpecific.swift
    public func addOverlay(_ overlay: GTKOverlay)
    public func removeOverlays(where shouldBeRemoved: (GTKOverlay) -> Bool = { _ in true })
}

public final class GTKOverlay {                         // Linux's, in Platforms/GTK
    public init(fill: @escaping @Sendable (OpaquePointer) -> Void)   // on GTK's thread, once, when it's first added;
                                                        // the host is a vertical GtkBox
    public var isHidden: Bool
    public func perform(_ work: @escaping @Sendable (OpaquePointer) -> Void)   // with the host, on GTK's thread
    public func setFrame(x: Double, y: Double, width: Double, height: Double)   // in points, from the webview's corner
}

public struct WindowConfiguration: Sendable {
    public var appKit: AppKitWindowConfiguration
    public var win32: Win32WindowConfiguration
    public var gtk: GTK4WindowConfiguration
    public init(appKit: AppKitWindowConfiguration = .init(),
                win32: Win32WindowConfiguration = .init(),
                gtk: GTK4WindowConfiguration = .init())

    public static let normal: WindowConfiguration
    public static let tool: WindowConfiguration       // the application's tool window
    public static func tool(hud: Bool) -> WindowConfiguration
    public static func tool(owner: Window, hud: Bool = false) -> WindowConfiguration

    public func minimumSize(_ size: Size?) -> WindowConfiguration
    public func maximumSize(_ size: Size?) -> WindowConfiguration
    public func resizable(_ isResizable: Bool) -> WindowConfiguration
    public func minimizable(_ isMinimizable: Bool) -> WindowConfiguration
    public func closable(_ isClosable: Bool) -> WindowConfiguration
    public func floating(_ isFloating: Bool) -> WindowConfiguration
    public func transparent(_ isTransparent: Bool) -> WindowConfiguration
    public func backgroundColor(_ color: Color?) -> WindowConfiguration   // until the page paints; alpha ignored
    public func inspectable(_ isInspectable: Bool) -> WindowConfiguration // the web engine's developer tools
    public func acceptsFileDrops(_ acceptsFileDrops: Bool) -> WindowConfiguration // didDropFiles(_:on:) and didDropImage(_:type:on:)
    public func frameless(_ isFrameless: Bool) -> WindowConfiguration
    public func icon(png: Data) -> WindowConfiguration
    public func icon(png: URL) -> WindowConfiguration   // reads the file now
    public func appKit(_ change: (inout AppKitWindowConfiguration) -> Void) -> WindowConfiguration
    public func win32(_ change: (inout Win32WindowConfiguration) -> Void) -> WindowConfiguration
    public func gtk(_ change: (inout GTK4WindowConfiguration) -> Void) -> WindowConfiguration
}

public struct AppKitWindowConfiguration: Sendable {
    public enum Kind { case window, panel }   // NSWindow or NSPanel
    public struct StyleMask: OptionSet { }    // titled, closable, miniaturizable, resizable,
                                              // utilityWindow, hudWindow (the last two only for panels)
    public enum Level { case normal, floating }
    public enum BackgroundColor { case standard, clear, color(Color) }
    public struct VisualEffect {              // NSVisualEffectView
        public var material: Material         // titlebar, sidebar, hudWindow, popover…
        public var blendingMode: BlendingMode // .behindWindow or .withinWindow
        public var state: State               // .followsWindowActiveState, .active or .inactive
    }

    public var kind: Kind                     // .window
    public var styleMask: StyleMask           // [.titled, .closable, .miniaturizable, .resizable]
    public var level: Level                   // .normal
    public var hidesOnDeactivate: Bool        // false
    public var acceptsFirstMouse: Bool        // false; true for tool windows
    public var isOpaque: Bool                 // true
    public var backgroundColor: BackgroundColor   // .standard
    public var hasShadow: Bool                // true
    public var webViewDrawsBackground: Bool   // true; false needs the ApplePrivateAPIs trait
    public var webViewIsInspectable: Bool     // true in debug builds; WKWebView's isInspectable, macOS 13.3+
    public var webViewAcceptsFileDrops = false // PageWebView takes drags that carry files or an image before WebKit
    public var visualEffect: VisualEffect?    // needs webViewDrawsBackground == false
    public var contentMinSize: Size?
    public var contentMaxSize: Size?
    public weak var owner: Window?
    public init()
}

public struct Win32WindowConfiguration: Sendable {
    public struct Style: OptionSet { }        // caption, minimizeBox, maximizeBox, thickFrame
    public struct ExtendedStyle: OptionSet { }   // toolWindow, topmost
    public var style: Style                   // all of them
    public var extendedStyle: ExtendedStyle   // none
    public var isOpaque: Bool                 // true
    public var webViewDrawsBackground: Bool   // true
    public var webViewIsInspectable: Bool     // true in debug builds; WebView2's AreDevToolsEnabled
    public var webViewAcceptsFileDrops = false // be.js posts dropped files with postMessageWithAdditionalObjects
    public var backgroundColor: Color?        // nil; the window's and WebView2's DefaultBackgroundColor
    public var isCloseEnabled: Bool           // true
    public var minimumClientSize: Size?
    public var maximumClientSize: Size?
    public weak var owner: Window?
    public var isOwnedByActiveWindow: Bool    // false; true for .tool, whose owner is the window activated last
    public var icon: URL?                     // the file of the window's icon, an .ico; nil for the system's
    public var pngIcon: Data?                 // the bytes of a PNG image that is the icon; used instead of icon
    public init()
}

public struct GTK4WindowConfiguration: Sendable {
    public var isResizable: Bool              // true; GTK's resizable
    public var isDeletable: Bool              // true; GTK's deletable, without which the user can't close it
    public var isDecorated: Bool              // true; GTK's decorated, without which the page fills the window
    public var isOpaque: Bool                 // true; false needs webViewDrawsBackground == false too
    public var webViewDrawsBackground: Bool   // true
    public var webViewIsInspectable: Bool     // true in debug builds; WebKitGTK's enable-developer-extras
    public var webViewAcceptsFileDrops = false // a GtkDropTargetAsync takes drags that carry files or an image first
    public var backgroundColor: Color?        // nil; the window's and the webview's
    public var minimumContentSize: Size?      // the webview's size request
    public var maximumContentSize: Size?      // only for size and fitting: GTK 4 has no maximum
    public weak var transientFor: Window?     // the window that GTK keeps this one above
    public var isTransientForActiveWindow: Bool   // false; true for .tool, transient for the window activated last
    public init()
}

public struct WindowPosition: Sendable {
    public enum Side {
        case leftTop, leftMiddle, leftBottom, rightTop, rightMiddle, rightBottom
        case aboveLeft, aboveCenter, aboveRight, belowLeft, belowCenter, belowRight
    }

    public static let cascade: WindowPosition            // the default
    public static let center: WindowPosition
    public static let topLeft, top, topRight, left, right, bottomLeft, bottom, bottomRight: WindowPosition
    public static func topLeft(margin: Double) -> WindowPosition   // and so on for each corner and side
    public static func beside(_ window: Window, _ side: Side, spacing: Double = 8) -> WindowPosition
    public static func point(_ point: Point) -> WindowPosition
}

public enum AttentionRequest: Sendable, Hashable { case informational, critical }

public enum WindowShape: Sendable, Hashable {          // only for a window without a frame
    public enum CornerStyle { case circular, continuous }
    case rectangle
    case roundedRectangle(cornerRadius: Double, style: CornerStyle = .continuous)
    case path(ShapePath)                                // filled with the nonzero winding rule
    case image(png: Data, scale: Double = 1, insets: EdgeInsets = .zero)   // stretched in nine parts
}

public struct ShapePath: Sendable, Hashable {          // points from the content area's top-left corner, y downwards
    public init()
    public init(_ draw: (inout ShapePath) -> Void)
    public var isEmpty: Bool { get }
    public mutating func move(to point: Point)
    public mutating func addLine(to point: Point)
    public mutating func addQuadCurve(to point: Point, control: Point)
    public mutating func addCurve(to point: Point, control1: Point, control2: Point)
    public mutating func closeSubpath()
    public mutating func addRect(_ rect: Rect)
    public mutating func addEllipse(in rect: Rect)
}

public struct Rect: Sendable, Hashable { public var origin: Point; public var size: Size }
public struct EdgeInsets: Sendable, Hashable { public var top, left, bottom, right: Double }

public struct FileDialog<Answer: Sendable>: Sendable {
    public var appKit: AppKitFileDialogConfiguration
    public var win32: Win32FileDialogConfiguration
    public var gtk: GTK4FileDialogConfiguration

    public static var openFile: FileDialog                           // Answer is URL?
    public static var openDirectory: FileDialog                      // URL?
    public static func saveFile(name: String = "") -> FileDialog     // URL?
    public static var openFiles: FileDialog                          // [URL]
    public static var openDirectories: FileDialog                    // [URL]

    public func title(_ title: String?) -> FileDialog
    public func buttonLabel(_ label: String?) -> FileDialog
    public func directory(_ url: URL?) -> FileDialog
    public func types(_ types: [FileType]) -> FileDialog
    public func appKit(_ change: (inout AppKitFileDialogConfiguration) -> Void) -> FileDialog
    public func win32(_ change: (inout Win32FileDialogConfiguration) -> Void) -> FileDialog
    public func gtk(_ change: (inout GTK4FileDialogConfiguration) -> Void) -> FileDialog
}

public struct MenuBar: Sendable {
    public var menus: [Menu]
    public init(_ menus: [Menu])
    public init(@MenuBarBuilder _ menus: () -> [Menu])
    @MainActor public static var standard: MenuBar    // application, File (Close), Edit, Window
}

public struct Menu: Sendable {
    public var title: String                          // & marks the mnemonic; && is an &
    public var items: [MenuItem]
    public var isEnabled: Bool                        // true; false disables its items too
    public init(_ title: String, items: [MenuItem])
    public init(_ title: String, @MenuBuilder items: () -> [MenuItem])
    public init(@MenuBuilder items: () -> [MenuItem])  // without a title, for a status item's menu
    @MainActor public static var application: Menu    // macOS only
    public static func application(@MenuBuilder _ items: () -> [MenuItem]) -> Menu
    @MainActor public static var edit: Menu
    @MainActor public static var window: Menu         // macOS only
    @MainActor public static func window(@MenuBuilder _ items: () -> [MenuItem]) -> Menu
    @MainActor public static func help(_ title: String? = nil, @MenuBuilder _ items: () -> [MenuItem]) -> Menu   // nil: helpMenu
    public func enabled(_ isEnabled: Bool) -> Menu
}

public struct MenuItem: Sendable {
    public var title: String
    public var shortcut: KeyboardShortcut?
    public var isEnabled: Bool                        // true
    public var isChecked: Bool                        // false
    public var submenu: Menu? { get }
    public var isSeparator: Bool { get }
    public init(_ title: String, shortcut: KeyboardShortcut? = nil, action: @escaping @MainActor () -> Void)
    public init(submenu: Menu)
    public static var separator: MenuItem
    @MainActor public static var about, services, hide, hideOthers, showAll, quit: MenuItem   // see A.15
    @MainActor public static var undo, redo, cut, copy, paste, delete, selectAll: MenuItem
    @MainActor public static var close, minimize, zoom, toggleFullScreen, bringAllToFront: MenuItem
    @MainActor public static func settings(action: @escaping @MainActor () -> Void) -> MenuItem
    public func title(_ title: String) -> MenuItem
    public func shortcut(_ shortcut: KeyboardShortcut?) -> MenuItem
    public func enabled(_ isEnabled: Bool) -> MenuItem
    public func checked(_ isChecked: Bool) -> MenuItem
}

public struct StandardTexts: Sendable, Hashable {    // Desktop.shared.standardTexts; & marks the mnemonic
    public var about, settings, services, hide, hideOthers, showAll, quit: String
    public var undo, redo, cut, copy, paste, delete, selectAll: String
    public var close, minimize, zoom, toggleFullScreen, bringAllToFront: String
    public var fileMenu, editMenu, windowMenu, helpMenu: String      // "&File", "&Edit", "&Window", "&Help"
    public var dialogTitle, okButton, cancelButton: String           // "Dialog", "OK", "Cancel"
    public init()                                                    // the platform's, in English; see A.15
}

@MainActor open class StatusItem {
    public init()
    public var isAttached: Bool { get }
    open var icon: StatusItemIcon { get }              // without images; one for the platform is needed
    open var toolTip: String? { get }                  // nil; also the label for accessibility
    open var menu: Menu? { get }                       // nil
    open var opensMenuOnClick: Bool { get }            // true; false: with a menu and no window, the click calls didClick()
    open var window: Window? { get }                   // nil; attached by the item, shown by a click
    open var keepsWindowLoaded: Bool { get }           // true; when false, attached by a click and closed when hidden
    open var showsWindowBeforeLoading: Bool { get }    // false: shown by a click once its page has loaded
    open func didClick()                               // a click that doesn't open the menu; shows or hides the window
    public func update()                               // reads them again, if the item is attached
}

public struct StatusItemIcon: Sendable, Hashable {
    public var appKit: AppKitStatusItemIcon
    public var win32: Win32StatusItemIcon
    public var gtk: GTK4StatusItemIcon
    public init(appKit: AppKitStatusItemIcon = .init(), win32: Win32StatusItemIcon = .init(), gtk: GTK4StatusItemIcon = .init())
    public static func png(_ any: Data, light: Data? = nil, dark: Data? = nil) -> StatusItemIcon
    public static func png(_ any: URL, light: URL? = nil, dark: URL? = nil) -> StatusItemIcon
    public static func appleSFSymbol(_ name: String) -> StatusItemIcon
    public func png(_ any: Data, light: Data? = nil, dark: Data? = nil) -> StatusItemIcon   // every platform
    public func png(_ any: URL, light: URL? = nil, dark: URL? = nil) -> StatusItemIcon     // read now
    public func appleSFSymbol(_ name: String) -> StatusItemIcon                            // macOS's; the last wins
    public func appKit(_ change: (inout AppKitStatusItemIcon) -> Void) -> StatusItemIcon
    public func win32(_ change: (inout Win32StatusItemIcon) -> Void) -> StatusItemIcon
    public func gtk(_ change: (inout GTK4StatusItemIcon) -> Void) -> StatusItemIcon
}

public struct AppKitStatusItemIcon: Sendable, Hashable {
    public enum Image: Sendable, Hashable { case sfSymbol(String), png(Data) }
    public var image: Image?                           // on either appearance, without its own
    public var lightImage: Image?
    public var darkImage: Image?
    public var scale: Double                           // 2: pixels in a point
    public var isTemplate: Bool                        // true
}

public struct Win32StatusItemIcon: Sendable, Hashable {
    public enum Image: Sendable, Hashable { case ico(URL), png(Data) }
    public var image: Image?                           // on a taskbar of either colour, without its own
    public var lightImage: Image?
    public var darkImage: Image?
}

public struct GTK4StatusItemIcon: Sendable, Hashable {
    public var themeName: String?                      // in the icon theme
    public var png: Data?                              // when the theme has no icon of that name
}

@resultBuilder public enum MenuBarBuilder { }         // menus, with if, for and #if
@resultBuilder public enum MenuBuilder { }            // items and menus, which become submenus

public struct KeyboardShortcut: Sendable, Hashable, ExpressibleByExtendedGraphemeClusterLiteral {   // "s" is ⌘S, Ctrl+S
    public struct Modifiers: OptionSet { }            // command, shift, option, control
    public enum Key {
        case character(Character)                     // in lowercase
        case delete, backspace, forwardDelete, escape, `return`, tab, space
        case upArrow, downArrow, leftArrow, rightArrow, home, end, pageUp, pageDown
        case function(Int)                            // F1–F12
    }
    public let key: Key
    public let modifiers: Modifiers
    public init(_ key: Key, modifiers: Modifiers = .command)
    public init(_ character: Character, modifiers: Modifiers = .command)
}

public struct FileType: Sendable, Hashable {
    public let name: String
    public let extensions: [String]           // without dots: "png"
    public init(_ name: String, extensions: [String])
}

public struct AppKitFileDialogConfiguration: Sendable {
    public var message: String?               // set by title(_:); the panels don't show their titles
    public var prompt: String?
    public var directoryURL: URL?
    public var identifier: String?
    public var allowedContentTypes: [FileType]
    public var canCreateDirectories: Bool     // false; true to choose directories or save
    public var showsHiddenFiles: Bool         // false
    public var treatsFilePackagesAsDirectories: Bool   // false
    public var canChooseFiles: Bool           // only to open; set by the presets
    public var canChooseDirectories: Bool     // only to open; set by the presets
    public var resolvesAliases: Bool          // only to open; true
    public var nameFieldStringValue: String   // only to save
    public var nameFieldLabel: String?        // only to save
    public var allowsOtherFileTypes: Bool     // only to save; false
    public var showsContentTypes: Bool        // only to save, on macOS 15 and later; false
    public init()
}

public struct Win32FileDialogConfiguration: Sendable {
    public var title: String?
    public var okButtonLabel: String?
    public var folder: URL?
    public var clientGUID: UUID?
    public var fileTypes: [FileType]
    public var forcesShowHidden: Bool         // false
    public var dereferencesLinks: Bool        // true
    public var addsToRecent: Bool             // true
    public var fileName: String               // only to save
    public var fileNameLabel: String?         // only to save
    public var isStrictAboutFileTypes: Bool   // only to save; false
    public init()
}

public struct GTK4FileDialogConfiguration: Sendable {   // GtkFileDialog's
    public var title: String?
    public var acceptLabel: String?
    public var initialFolder: URL?
    public var filters: [FileType]
    public var isModal: Bool                  // true
    public var initialName: String            // only to save
    public init()
}

public struct PrintDialog: Sendable {
    public let document: PrintDocument
    public var appKit: AppKitPrintConfiguration
    public var win32: Win32PrintConfiguration
    public var gtk: GTK4PrintConfiguration

    public static func print(_ document: PrintDocument) -> PrintDialog

    public func jobName(_ name: String?) -> PrintDialog                // macOS only; Windows uses the page's title
    public func orientation(_ orientation: PrintOrientation?) -> PrintDialog
    public func showsDialog(_ shows: Bool) -> PrintDialog              // false prints to the default printer
    public func printsBackgrounds(_ prints: Bool) -> PrintDialog
    public func appKit(_ change: (inout AppKitPrintConfiguration) -> Void) -> PrintDialog
    public func win32(_ change: (inout Win32PrintConfiguration) -> Void) -> PrintDialog
    public func gtk(_ change: (inout GTK4PrintConfiguration) -> Void) -> PrintDialog
}

public enum PrintDocument: Sendable, Hashable {
    case page(Page)                 // printed by a hidden webview, after its load event
    case pdf(Data)
    case pdfFile(URL)               // a file URL
}

public enum PrintOutcome: Sendable, Hashable { case printed, cancelled, failed }
public enum PrintOrientation: Sendable, Hashable { case portrait, landscape }

public struct AppKitPrintConfiguration: Sendable {
    public enum PDFScaling: Sendable, Hashable { case none, toFit, downToFit }
    public var jobTitle: String?
    public var orientation: PrintOrientation?          // nil for the system's
    public var showsPrintPanel: Bool                   // true
    public var showsProgressPanel: Bool                // true
    public var printsBackgrounds: Bool                 // true
    public var pdfScaling: PDFScaling                  // downToFit
    public var rotatesPDFPages: Bool                   // true
    public init()
}

public struct Win32PrintConfiguration: Sendable {
    public var orientation: PrintOrientation?          // nil for the printer's
    public var showsDialog: Bool                       // true
    public var printsBackgrounds: Bool                 // true
    public var printsHeaderAndFooter: Bool             // false
    public var scaleFactor: Double                     // 1, from 0.1 to 2
    public init()
}

public struct GTK4PrintConfiguration: Sendable {
    public var orientation: PrintOrientation?          // nil for the system's
    public var showsDialog: Bool                       // true; GtkPrintDialog
    public var printsBackgrounds: Bool                 // true; WebKitGTK's print-backgrounds
    public var title: String?                          // the dialog's title, nil for the system's
    public init()
}

public struct ModalDialog: Sendable {
    public let message: ModalDialogMessage
    public let inputs: [ModalDialogField]                       // the actions receive their texts in this order
    public let beforeAnyAction: @MainActor () async -> Void   // runs before the action that ends the dialog
    public let actions: [ModalDialogAction]                     // the last is the primary one

    public init(message: ModalDialogMessage,
                inputs: [ModalDialogField] = [],
                beforeAnyAction: @escaping @MainActor () async -> Void = {},
                actions: [ModalDialogAction])                   // none is a programming error

    @MainActor public static func acknowledgement(title: String = "", message: String,
                                                  okButtonTitle: String? = nil) -> ModalDialog   // nil: okButton
    @MainActor public static func binaryOption(title: String = "",
                                    message: String,
                                    beforeAnyAction: @escaping @MainActor () async -> Void = {},
                                    secondaryTitle: String? = nil,            // the cancel action; nil: cancelButton
                                    secondaryAction: @escaping @MainActor ([String]) async -> Void = { _ in },
                                    primaryTitle: String? = nil,              // nil: okButton
                                    primaryAction: @escaping @MainActor ([String]) async -> Void = { _ in }) -> ModalDialog
}

public struct ModalDialogMessage: Sendable, Hashable {
    public let title: String
    public let message: String
    public init(_ title: String, _ message: String)
}

public struct ModalDialogField: Sendable, Hashable {
    public let title: String                                    // over the field; empty for none
    public let initialValue: String
    public let hideCharacters: Bool                             // dots instead of the characters, as for a password
    public init(_ title: String, initialValue: String = "", hideCharacters: Bool = false)
}

public struct ModalDialogAction: Sendable {
    public let title: String
    public let action: @MainActor ([String]) async -> Void    // receives the fields' texts, in their order
    public private(set) var isCancel: Bool                      // false; the Escape key's, and the dismissed dialog's

    public init(_ title: String, _ action: @escaping @MainActor ([String]) async -> Void = { _ in })
    public func cancel(_ isCancel: Bool = true) -> ModalDialogAction   // more than one is a programming error
}

@MainActor public final class UserSettings {
    public init(appKit: AppKitUserSettingsConfiguration?,     // nil: kept only in memory on that platform
                win32: Win32UserSettingsConfiguration?,
                linux: LinuxUserSettingsConfiguration?)
    public subscript(key: String) -> UserSetting? { get set }  // nil removes; "" or "Zoom" beside "zoom": programming errors
    public var allKeys: [String] { get }                       // sorted
    public func removeAll()
}

@MainActor public final class Secrets {          // Desktop.shared.secrets, in the system's store
    public nonisolated static let maximumSize = 2560   // bytes, on every platform: the Credential Manager's limit
    public func data(for key: String) async throws(SecretsError) -> Data?     // nil if there's none
    public func string(for key: String) async throws(SecretsError) -> String? // nil if none or not UTF-8
    public func keys() async throws(SecretsError) -> [String]                 // in alphabetical order
    public func set(_ value: Data, for key: String) async throws(SecretsError)
    public func set(_ value: String, for key: String) async throws(SecretsError)
    public func remove(_ key: String) async throws(SecretsError)              // none isn't an error
    public func removeAll() async throws(SecretsError)
}                                                 // keys: lower-case ASCII letters, digits, ".", "_" and "-"

public enum SecretsError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidName(String)                   // programming error: no applicationID, or a key that breaks the rule
    case tooLarge                              // more than Secrets.maximumSize bytes
    case unavailable(UnavailableReason)        // no store, and what is missing
    case denied                                // the user refused
    case failed(String)                        // what the system said, also in SwiftDuet's log
    public enum UnavailableReason: Hashable, Sendable, CaseIterable, CustomStringConvertible {
        case noSessionBus, noSecretService, noDefaultCollection   // Linux
        case lockedKeychain, noKeychain                           // macOS
        case noLogonSession                                       // Windows
    }
}

public enum UserSetting: Sendable, Equatable,                  // literals of each case; .int(1) == .double(1)
                         ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
                         ExpressibleByStringLiteral, ExpressibleByArrayLiteral {
    case bool(Bool), int(Int), double(Double), string(String), strings([String]), data(Data)   // Double finite
    public var bool: Bool? { get }
    public var int: Int? { get }                               // also a whole Double, and their texts
    public var double: Double? { get }                         // also an Int, and their texts (Windows)
    public var string: String? { get }
    public var strings: [String]? { get }
    public var data: Data? { get }
}

public struct AppKitUserSettingsConfiguration: Sendable, Hashable {
    public var suiteName: String?                      // a domain of UserDefaults; nil for the standard one
    public init(suiteName: String? = nil)
}

public struct Win32UserSettingsConfiguration: Sendable, Hashable {
    public var company: String
    public var application: String
    public var keyPath: String { get }                 // Software\<company>\<application>, under HKEY_CURRENT_USER
    public init(company: String, application: String)
}

public struct LinuxUserSettingsConfiguration: Sendable, Hashable {
    public var directory: String                       // $XDG_CONFIG_HOME/<directory>/settings.json
    public init(directory: String)
}

@MainActor public final class Clipboard {              // used before Desktop.run(): programming error
    public static let shared: Clipboard
    public func text() async -> String?                // nil while the clipboard has files
    public func setText(_ text: String)
    public func pngImage() async -> Data?              // converted to PNG; nil while the clipboard has files
    public func setPNGImage(_ png: Data)               // offered as PNG and the platform's usual format
    public func fileURLs() async -> [URL]?             // files that were cut too
    public func setFileURLs(_ urls: [URL])             // as a copy; none, or a URL not of a file: programming error
    public func clear()
}

public protocol Page: Sendable, Hashable {     // what a Window's page returns
    var startPath: String { get }              // where the window starts; "/" by default; a "?": programming error
    var startQueryItems: [URLQueryItem] { get }  // the query it starts with, encoded by SwiftDuet; none by default
    func response(to request: PageRequest) async throws -> PageResponse
}

public struct LocalPage: Page {                // serves the whole directory of the index file
    public let index: URL                      // equal when the index files and the queries are
    public let startQueryItems: [URLQueryItem]
    public init(index: URL, queryItems: [URLQueryItem] = [],   // overrides: asked first; nil leaves it to the page
                overrides: @escaping @Sendable (PageRequest) async throws -> PageResponse? = { _ in nil })
}

public struct LiteralPage: Page {              // HTML in UTF-8, at the root, whatever the query
    public let startQueryItems: [URLQueryItem]   // equal when the HTML and the queries are
    public init(html: Data, queryItems: [URLQueryItem] = [],
                overrides: @escaping @Sendable (PageRequest) async throws -> PageResponse? = { _ in nil })
    public init(html: String, queryItems: [URLQueryItem] = [],
                overrides: @escaping @Sendable (PageRequest) async throws -> PageResponse? = { _ in nil })
}

public struct ExternalPage: Page {             // development only; loaded from its URL, answers 404 at SwiftDuet's origin
    public let url: URL
    public init(url: URL)
}

public struct WebSitePage: Page {              // another site's page, without the bridge; answers 404 at SwiftDuet's origin
    public let url: URL                        // http or https, with a host
    public let callback: URL?
    public init(url: URL, callback: URL? = nil)
}

// The Cassette module (import Cassette)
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

public struct CassetteError: Error, Hashable, CustomStringConvertible { public let description: String }

// The CassettePacking module (import CassettePacking)
public extension Cassette {
    @discardableResult static func pack(_ directory: URL, to destination: URL,
                                        mimeTypes: [String: String] = [:], force: Bool = false) throws -> Bool
}

// The LoopbackRedirect module (import LoopbackRedirect)
public struct LoopbackRedirectListener: ~Copyable, Sendable {   // one listener, one redirect
    public let redirectURI: URL                // http://127.0.0.1:<port><path>
    public init(path: String = "/") throws(LoopbackRedirectError)   // listens at once, at a free port
    public consuming func waitForRedirect(respondingWith page: String, timeout: TimeInterval) async throws -> URL
                                               // the GET of path; others get 404 or 405; CancellationError;
                                               // closes the socket when it ends
    @available(macOS 13, *)
    public consuming func waitForRedirect(respondingWith page: String, timeout: Duration) async throws -> URL
}

public enum LoopbackRedirectError: Error, Equatable, Sendable, CustomStringConvertible {
    case socketFailed(String)                  // the function that failed, such as "bind"
    case timedOut
}

// SwiftDuetTesting module (import SwiftDuetTesting) — debug builds only.
// SwiftDuetTestPagePlugin generates typed extensions on State, History, Invocations, Answers and Questions.
@MainActor public final class TestPage<W: Window> {   // simulated page connected to an unattached window
    public let window: W
    public private(set) var messages: [String]  // raw outgoing JSON messages, in order
    public init(for window: W) throws           // sends hello; throws TestPageError if attached or WebSitePage
    public var state: State                     // latest @Tell values: try page.state.credit
    public var history: History                 // every received @Tell value: try page.history.credit
    public var invoke: Invocations              // @Invocable methods: try page.invoke.buy(.cola)
    public var answer: Answers                  // @Ask handlers: page.answer.wantsReceipt { soda in true }; nil removes
    public var question: Questions              // hold next @Ask question: page.question.wantsReceipt()
    public var isConnected: Bool
    public var pendingQuestions: [PendingQuestion]   // unanswered questions, in order (name + JSON arguments)
    public func reload(sourceLocation: SourceLocation = #_sourceLocation)   // cancels pending asks; re-sends hello
    public func failNavigation(sourceLocation: SourceLocation = #_sourceLocation)   // cancels pending asks; resends state
    public func disconnect()                    // simulates closing the window
    public func wait(timeout: TimeInterval = 5, until condition: (State) throws -> Bool) async throws
    @available(macOS 13, *)
    public func wait(timeout: Duration, until condition: (State) throws -> Bool) async throws
    public func expireAll(sourceLocation: SourceLocation = #_sourceLocation)   // records an issue for timeout-less asks
}

@MainActor public final class TestQuestion<Arguments, Answer> {   // Arguments: Void, single type, or named tuple
    public let name: String                    // JavaScript question name
    public var isAsked: Bool
    public var isPending: Bool
    @discardableResult public func asked(timeout: TimeInterval = 5) async throws -> Arguments
    @available(macOS 13, *) @discardableResult public func asked(timeout: Duration) async throws -> Arguments
    public func answer(_ answer: Answer, sourceLocation: SourceLocation = #_sourceLocation)
    public func fail(type: String, message: String, sourceLocation: SourceLocation = #_sourceLocation)
    public func expire(sourceLocation: SourceLocation = #_sourceLocation)   // immediately fails with AskError.timeout
}

public struct BeError: Error, Hashable, Sendable, CustomStringConvertible, LocalizedError {
    public let type: String                    // e.g. Swift error type name or "ProtocolError"
    public let message: String
    public init(type: String, message: String)
}

public struct TestPageError: Error, Hashable, Sendable, CustomStringConvertible, LocalizedError {
    public let description: String
    public init(_ description: String)
}

public struct CassettePage: Page {             // serves the directory of the index file in the cassette
    public let cassette: Cassette?             // nil if no embedded cassette had the name
    public let index: String                   // such as "index.html" or "settings/index.html"
    public let startQueryItems: [URLQueryItem]
    public init(_ cassette: Cassette, index: String = "index.html", queryItems: [URLQueryItem] = [],
                overrides: @escaping @Sendable (PageRequest) async throws -> PageResponse? = { _ in nil })
    public init(embedded name: String = "Main", index: String = "index.html", queryItems: [URLQueryItem] = [],
                overrides: @escaping @Sendable (PageRequest) async throws -> PageResponse? = { _ in nil })
}

public struct PageRequest: Sendable, Hashable {
    public enum Method: Sendable, Hashable { case get, head }   // a HEAD needn't read the content
    public let url: URL                  // at SwiftDuet's origin
    public let method: Method
    public let path: String              // decoded; always starts with "/"
    public let queryItems: [URLQueryItem]
    public let range: PageRange?         // from the Range header; nil for the whole resource
    public init(url: URL, method: Method = .get, range: PageRange? = nil)
}

public enum PageRange: Sendable, Hashable {
    case from(Int)                       // bytes=500-
    case between(ClosedRange<Int>)       // bytes=500-999
    case last(Int)                       // bytes=-500
    public func bytes(in length: Int) -> Range<Int>?   // nil if it selects nothing
}

public struct PageResponse: Sendable, Hashable {
    public enum ContentRange: Sendable, Hashable {
        case part(offset: Int, length: Int?)   // nil: the length isn't known
        case unsatisfiable(length: Int)
    }
    public static let notFound: PageResponse
    public var status: Int               // 200–299 or 400–599
    public var mimeType: String
    public var body: Data
    public var contentRange: ContentRange?
    public init(_ body: Data, mimeType: String, status: Int = 200)
    public init(_ body: Data, fileExtension: String, status: Int = 200)
    public init(status: Int)             // the status in plain text, as SwiftDuet's own errors
    public static func part(_ body: Data, at offset: Int, of length: Int?, mimeType: String) -> PageResponse        // 206
    public static func part(_ body: Data, at offset: Int, of length: Int?, fileExtension: String) -> PageResponse
    public static func rangeNotSatisfiable(length: Int) -> PageResponse                                             // 416
}

public enum AskError: Error {
    case noAnswer
    case timeout
    case cancelled
    case failed(type: String, message: String)
    case protocolError(String)   // thrown only in release builds
}

public struct SDLogger: Sendable {
    public enum Level: String, Sendable, Hashable, CaseIterable, Comparable, CustomStringConvertible {
        case trace, debug, info, notice, warning, error, critical   // swift-log's, from the least severe
    }
    public enum Destination: Sendable, Hashable {
        case systemLog        // on Apple's platforms: os.Logger
        case swiftLog         // elsewhere, with the optional WithAppleSwiftLog trait
        case standardOutput   // elsewhere, without it: written by a queue of its own
    }
    public static var defaultMinimumLevel: Level   // debug in debug builds, info in release builds
    public let subsystem: String                   // such as com.example.Clicker
    public let category: String                    // such as Counter
    public var minimumLevel: Level                 // less severe messages aren't built
    public let sinks: [SDLoggerSink]               // destinations; defaults to [.console]
    public var destination: Destination           // console backend selected at build time
    public init(subsystem: String, category: String, minimumLevel: Level = SDLogger.defaultMinimumLevel,
                sinks: [SDLoggerSink] = [.console])
    public func log(level: Level, _ message: @autoclosure () -> String,
                    file: String = #fileID, function: String = #function, line: UInt = #line)
    // trace, debug, info, notice, warning, error, and critical, with the same parameters except level;
    // on standard output and in files, critical flushes synchronously before returning
}

public enum SDLoggerSink: Sendable {
    case console                   // platform console: system log, swift-log, or standard output (per Destination)
    case file(URL)                 // appends to file (creating parent directories) on a shared per-file serial queue
    case array(SDLoggerLogArray)   // in-memory array for tests; appends synchronously on the calling thread
}

public final class SDLoggerLogArray: Sendable {   // thread-safe
    public init()
    public var entries: [SDLoggerLogEntry] { get }   // snapshot copy in submission order
    public func removeAll()
}

public struct SDLoggerLogEntry: Sendable, Hashable {
    public let date: Date, level: SDLogger.Level, subsystem: String, category: String, message: String
    public var label: String { get }                 // "<subsystem>.<category>", or subsystem if category is empty
    public init(date: Date, level: SDLogger.Level, subsystem: String, category: String, message: String)
}

@attached(member) public macro Exposed(_ path: String? = nil)
@attached(accessor) @attached(peer) public macro Tell(_ name: String? = nil, emit: TellEmission = .onChange)
@attached(peer) public macro Invocable(_ name: String? = nil, arguments: JavaScriptArguments = .positional)
@attached(body) public macro Ask(_ name: String? = nil,
                                 arguments: JavaScriptArguments = .positional,
                                 timeout: TimeInterval? = 10)      // seconds; nil waits without limit
@available(macOS 13, *)
@attached(body) public macro Ask(_ name: String? = nil,
                                 arguments: JavaScriptArguments = .positional,
                                 timeout: Duration)
public enum TellEmission: Sendable { case onChange, always }
public enum JavaScriptArguments: Sendable { case positional, object }
```

### A.2 Application events

| Method | When it is called |
|---|---|
| `didFinishLaunching()` | The application has launched. The usual place to attach the first windows. |
| `shouldTerminate()` | Termination was requested, after every attached window agreed to close; on Linux, also by `SIGTERM`. Returning `false` cancels it. |
| `willTerminate()` | The application is about to terminate for real. Last chance to save data. |
| `shouldReopen(hasVisibleWindows:)` | macOS: the user clicked the Dock icon. Windows and Linux, with `isSingleInstance`: the application was launched again without files or URLs. Useful for attaching a window again when none is visible. |
| `open(urls:)` | The application was asked to open files or URLs associated with it, or URLs of its schemes, `Desktop.shared.urlSchemes` (declared in `Info.plist` on macOS, with `URLSchemes` or `InfoPlist` in a profile of `sd-cli bundle`). On Windows and Linux, the arguments of the command line, before `didFinishLaunching()`: each that starts with a scheme and `://` is a URL, each other a file's path, except options, which start with `-`, until `--`; with `isSingleInstance`, also those of an instance launched later. |
| `isSingleInstance` | Read in `run()`, on Windows and Linux: whether an instance launched while another runs gives the other what it was launched to open, and exits. |
| `menuBar` | Read when the application starts to run, when the delegate is replaced, and when `Desktop.shared.updateMenuBar()` is called. |

### A.3 Window events

| Event | When it is called |
|---|---|
| `didAttach()` | The native window and the webview have been created and the page has started loading. |
| `didLoad()` | The page has finished loading. By default, it shows the window. It runs on every load, so a hidden window is shown again when its page reloads, unless it is overridden. |
| `didResize(to:)` | The size of the content area has changed. |
| `didMove(to:)` | The window's position has changed (where position is available). |
| `didMinimize()` | The window was minimised. |
| `didMaximize()` | The window became maximised. |
| `didRestore()` | The window is no longer minimised or maximised. |
| `didGainFocus()` | The window started receiving keyboard input. |
| `didLoseFocus()` | The window stopped receiving keyboard input. |
| `mouseDidEnter()` | The mouse entered the content area, whether the window is active or not. With a button pressed, it's called when the button is released. |
| `mouseDidLeave()` | The mouse left the content area, or the window was hidden, minimised or completely covered under the mouse. It isn't called when the window closes. |
| `didChangeLocation(to:)` | The address of the page changed: it went to another page, a server redirected it, or it changed its own address with `history.pushState` or a link to one of its sections. `currentLocation` is already the new one. |
| `didReachCallback(_:)` | A navigation of the window's `WebSitePage` reached the page's callback, and was cancelled before anything was loaded. |
| `didDropFiles(_:on:)` | The user dropped files on one of the page's drop zones, in a window that accepts file drops. |
| `didDropImage(_:type:on:)` | The user dropped an image that isn't a file, such as one from a browser, on one of the page's drop zones, in a window that accepts file drops. |
| `shouldClose()` | The user asked to close the window, or the application is about to terminate. Returning `false` cancels. |
| `didClose()` | The window was closed. |

### A.4 Size and position

| Property | Meaning |
|---|---|
| `size` | Size of the content area, without the title bar. Changing it resizes the window; the user resizing it calls `didResize(to:)`. `nil` in `init` means fitting the window to its page. |
| `minimumSize(_:)` | Configuration modifier: minimum size of the content area, or `nil`. A smaller `size` is clamped to it. On macOS, `appKit.contentMinSize`; on Linux, `gtk.minimumContentSize`, the webview's size request. |
| `maximumSize(_:)` | Configuration modifier: maximum size of the content area, or `nil`. A larger `size` is clamped to it. Where it conflicts with the minimum, the minimum wins. On macOS, `appKit.contentMaxSize`; on Linux, `gtk.maximumContentSize`, which GTK 4 can't impose on the user. |
| `icon(png:)` | Configuration modifier: the bytes of a PNG image (`Data`), or the file at a URL, which is read at once, as the window's own icon. On Windows, `win32.pngIcon`, drawn in the size of each screen when the window is attached and when it moves to a screen of another scale; on Linux, `gtk.pngIcon`, decoded into a `GdkTexture` and given to the desktop with `gdk_toplevel_set_icon_list` when the window is attached. On Windows, it takes the place of `win32.icon`, an `.ico` file, which only that platform's settings have. |
| `position` | Top-left corner of the window, including the frame, measured from the top-left corner of the main screen. Coordinates can be negative on other screens. Setting `nil` centres the window. |

A window without a size is created with 800 × 600. When its page first loads, before `didLoad()`, it is resized once to the page's natural width and to the page's height at that width, at least 200 × 100 and within the screen and the maximum size. Unless its position was a point, it is then placed again with its new size.

| `WindowPosition` | Where the window appears |
|---|---|
| `.cascade` (the default) | 24 points down and to the right of the last attached window; centred if there's none; back at the top-left corner if it would leave the screen. |
| `.center` | The centre of the screen's visible area, without the menu bar and the Dock. |
| `.topLeft`, `.top`, `.topRight`, `.left`, `.right`, `.bottomLeft`, `.bottom`, `.bottomRight` | That corner or side of the visible area, 20 points in from its edges; the functions of the same names take another margin. |
| `.beside(window, side, spacing: 8)` | Beside another, attached, window: on its left (`.leftTop`, `.leftMiddle`, `.leftBottom`) or its right (`.rightTop`…), with the tops, the middles or the bottoms aligned; above it (`.aboveLeft`, `.aboveCenter`, `.aboveRight`) or below it (`.belowLeft`…), with the left edges, the centres or the right edges aligned. |
| `.point(Point)` | The top-left corner at that point, even off the screen. |

Except at a point, a window that would leave the visible area is moved back into it.

| Platform | Read `position` | Change `position` | `didMove(to:)` |
|---|---|---|---|
| macOS | yes | yes | yes |
| Windows | yes | yes | yes |
| Linux | `nil` | ignored, with a warning in the log | never called |

### A.5 Serving

| Platform | Origin |
|---|---|
| macOS, Linux | `be://be.localhost` |
| Windows | `https://be.localhost` |

| Page | Served |
|---|---|
| `LocalPage` | The start page is `be://be.localhost/<index file>`, followed by its query, if it has one. Every file inside the index file's directory, including subdirectories, with its MIME type, whatever the request's query. Missing files: 404. Paths that leave the directory (`..`, `%2e%2e`, `%2f`, symbolic links pointing outside): 403. On Windows, names with control characters or any of `\ : * ? " < > \|`, names that end with a dot or a space, and the names of devices (`NUL`, `COM1.js`…): 403. Methods other than `GET` and `HEAD`: 405. |
| `LiteralPage` | The start page is `be://be.localhost/`, followed by its query, if it has one. The root returns the HTML, whatever the request's query, or a part of it for a range; every other path: 404. |
| `CassettePage` | The start page is `be://be.localhost/<index file's name>`, followed by its query, if it has one. Every file of the cassette inside the index file's directory, with the MIME type that the cassette records, whatever the request's query. Missing files and directories: 404. Paths that leave the directory (`..`, `%2e%2e`, `%2f`, `%00`): 403. Ranges: 206 with at most 1 MiB, or 416. A compressed file whose block can't be decompressed: 500. A missing index file, an index that isn't a relative path, or a name that no embedded cassette has: programming errors; without a cassette, every path is 404. |
| Any other page | The start page is `be://be.localhost` followed by its `startPath`, `/` by default, and the query of its `startQueryItems`, whose names and values are percent-encoded, `&`, `=`, `+` and `#` included, with no `?` when there are none; a start path that doesn't start with `/` is a programming error, and the window starts at `/`, and one with a `?` is too, and the window starts at what comes before it. Every `GET` and `HEAD` to the origin goes to the page's `response(to:)`, with its method, its query and its range, whose response is sent with `Content-Type` (UTF-8 for text without parameters), `Content-Length` and, for HTML, the `Content-Security-Policy`; a `HEAD` gets no body, and no `Content-Length` if the page sent an empty body. A part gets `Content-Range: bytes <first>-<last>/<length or *>`, and a range that can't be satisfied `Content-Range: bytes */<length>`, both with `Accept-Ranges: bytes`. Other methods: 405, without asking the page. An error thrown by the page: 500, with a warning in the log. A programming error, then 500: a status outside 200–299 and 400–599; a request with a range answered with the whole content (a status of 200–299 that isn't a part); a request without one answered with a part or 416; a part that's empty, outside the content, that doesn't start where the range does or goes past its end; a 416 for a range that selects bytes. |
| Ranges | The `Range` header is read when it has one range (`bytes=0-499`, `bytes=500-`, `bytes=-500`); one that can't be read, or with several ranges, asks for the whole resource. Only a `GET` has a range: a `HEAD`'s is ignored. `LocalPage`: 206 with `Content-Range`, at most 1 MiB, or 416 with `Content-Range: bytes */<length>` when the range selects nothing; only the part sent is read, and nothing for a `HEAD`, which then has no `Content-Length`; the file read last stays open until another is asked for. `LiteralPage`: 206 with a part of the HTML, or 416. Any other page answers them itself. |
| `ExternalPage` | Loaded directly from its URL, with its query, with the bridge on any host. Release builds write a warning in the log. |
| `overrides` of a `LocalPage`, `LiteralPage` or `CassettePage` | Asked first about every `GET` and `HEAD` to the origin, the start page's included. Its response is sent under the rules of any other page, ranges included; `nil` leaves the request to the page. An error that it throws: 500, with a warning in the log. |
| `WebSitePage` | Loaded directly from its URL, with its query, without `be.js` or the bridge, and without a `Content-Security-Policy` of SwiftDuet's. A URL that isn't `http` or `https`, or has no host, is a programming error, and the window shows nothing. |

### A.6 Navigation

| Request | What happens |
|---|---|
| Main-frame navigation within the application's origin (`be://be.localhost` or, with `ExternalPage`, the development server's origin) | Allowed. |
| Main-frame navigation to another origin (a link, `location.href = …`, a form) | Cancelled. If the scheme is `http`, `https` or `mailto`, the URL is opened in the system's browser or mail client. |
| New window (`target="_blank"`, `window.open`) | Never creates a webview. For another origin, the previous rule applies. For the application's own origin, the request is ignored with a warning in the log. |
| Any other scheme (`file:`, other applications' schemes…) | Ignored, with a warning in the log. |
| Navigation inside frames | Not intercepted. Frames have no access to the backend. |
| `WebSitePage`: main-frame navigation to any `http` or `https` URL | Allowed. `mailto` and other schemes follow the rules above. |
| `WebSitePage`: navigation, or new window, that reaches the page's `callback` (the same scheme and origin, and a path that is the callback's or goes on from it, whatever the query and fragment) | Cancelled before anything is loaded, and given to `didReachCallback(_:)`, before any other rule. On Windows, the windows' thread cancels it, and the window learns of it afterwards. On Linux, a frame's navigation is intercepted too, because WebKitGTK doesn't say which frame navigates. |

### A.7 Content-Security-Policy

HTML pages that SwiftDuet serves carry this header by default:

```text
Content-Security-Policy: script-src 'self'; object-src 'none'; base-uri 'self'
```

| Directive | Effect |
|---|---|
| `script-src 'self'` | Only scripts from files served by the application run. Inline scripts, `eval` and scripts from other servers are blocked. |
| `object-src 'none'` | Blocks plugins (`<object>`, `<embed>`). |
| `base-uri 'self'` | Prevents a `<base>` element from redirecting relative paths to another server. |

Styles, images, fonts, `fetch` requests and frames are not restricted. `Window.contentSecurityPolicy` replaces the policy, or removes it with `nil`. A `<meta http-equiv="Content-Security-Policy">` in the page can only add restrictions. `ExternalPage`s get no header, so a page can work in development and fail with `LocalPage`: test the final build with `LocalPage`. `be.js`, and the messages Swift sends to the page, are not affected by the policy, and `'self'` matches the custom scheme (both confirmed on macOS).

### A.8 Message protocol

| Platform | JavaScript → Swift | Swift → JavaScript |
|---|---|---|
| macOS | `WKScriptMessageHandler` | `callAsyncJavaScript` |
| Linux | WebKitGTK script messages, in a script world of SwiftDuet's | `webkit_web_view_call_async_javascript_function` |
| Windows | `WebMessageReceived` | `PostWebMessageAsJson` |

| Message | Direction | Example |
|---|---|---|
| `hello` | JS → Swift | `{"t":"hello"}`. Swift replies with a `tell` containing all state. |
| `invoke` | JS → Swift | `{"t":"invoke","id":7,"name":"click","args":{"direction":"up"}}` |
| result | Swift → JS | `{"id":7,"ok":null}` |
| error | Swift → JS | `{"id":7,"error":{"type":"FileNotFound","message":"…"}}` |
| `tell` | Swift → JS | `{"t":"tell","values":{"count":3}}` |
| `ask` | Swift → JS | `{"t":"ask","id":3,"name":"canClose","args":{}}` |
| `answer` | JS → Swift | `{"t":"answer","id":3,"ok":true}` or `{"t":"answer","id":3,"error":{"type":"…","message":"…"}}`. When no handler is registered for the question, the error's type is `NoAnswer`. |
| `drag` | JS → Swift | `{"t":"drag","clicks":1}`, sent by `be.js` when the user presses a `data-be-drag` element. One click moves the window; two do what double-clicking a title bar does. No reply. |
| `fileDrag` | Swift → JS | `{"t":"fileDrag","x":12,"y":40}` while a drag that carries files or an image moves over the page, in CSS pixels, and `{"t":"fileDrag"}` when it leaves. On macOS and Linux, in a window that accepts file drops. No reply. |
| `fileDrop` | Swift → JS | `{"t":"fileDrop","id":4,"x":12,"y":40}` when files or an image are dropped at that point. Swift keeps them until the reply. On macOS and Linux. |
| `drop` | JS → Swift | `{"t":"drop","id":4,"zone":"attachments"}`, the reply to `fileDrop`, with `"zone":null` outside the drop zones; on Windows, `{"t":"drop","zone":"attachments","batch":2,"files":3}`, sent with the page's batch of dropped `File` objects, whose paths the platform adds. No reply, even when it's invalid. |
| `fileData` | Swift → JS | `{"t":"fileData","batch":2,"index":1}`, on Windows, for the bytes of a posted file whose path didn't come. |
| `fileData` | JS → Swift | `{"t":"fileData","batch":2,"index":1,"type":"image/webp","data":"UklGR…"}`, the reply, in Base64, with `null` for both when the page no longer has the file or can't read it. No reply. |

Invocation identifiers are chosen by the page; question identifiers and drop identifiers are separate sequences kept by Swift. Unknown keys in a message are refused.

### A.9 The `be` object

```js
be.ready                                        // Promise: resolved when the initial state arrives
be.state.count                                  // read-only; assigning throws TypeError
const stop = be.listen("count", v => …)         // called right away (if there is a value) and on every change
await be.invoke("click", { direction: "up" })   // resolves with the returned value; rejects with BeError
const unanswer = be.answer("canClose", async args => …)   // answers a question from Swift
be.BeError                                      // the class of errors thrown by @Invocable methods
```

`be.answer` allows one handler per name: registering another throws `TypeError` until the first is removed. A handler returns a value or a `Promise`; `undefined` becomes `null`.

```html
<header data-be-drag>                      <!-- pressing it moves the window -->
  <h1>Notes</h1>
  <button>Close</button>                   <!-- controls keep their clicks -->
  <div data-be-drag="false">…</div>        <!-- and so does this, with what it contains -->
</header>
```

```html
<section data-be-drop="attachments">       <!-- files dropped here reach didDropFiles(_:on:) as "attachments" -->
  <span>Drop the attachments here</span>   <!-- and so do those dropped on what it contains -->
</section>
<style>[data-be-drop-active] { outline: 2px dashed }</style>   <!-- the zone under a drag that carries files -->
```

### A.10 `@Tell`, `@Invocable` and `@Ask` rules

| Rule | `@Tell` | `@Invocable` | `@Ask` |
|---|---|---|---|
| Declaration | A `var` in the body of an `@Exposed` class; not `static`, `lazy`, `weak` or with accessors. | A method in the body of an `@Exposed` class; synchronous, not generic or `static`. | A method without a body in the body of an `@Exposed` class; `async throws(AskError)`, not generic or `static`. |
| Types | `Encodable`; also `Equatable` with `.onChange`. | Parameters `Decodable`; result `Encodable`. | Parameters `Encodable`; result `Decodable`: the answer, which is required. |
| JavaScript name | The property's name, or the one given. A valid JavaScript identifier, not a reserved word, unique in the class. | The method's name, or the one given. Same rules; overloads need their own names. | The method's name, or the one given. Same rules. |
| Arguments | — | Named after the parameter's label, or its internal name when the label is `_`. Optional parameters accept `null` or absence. Not supported: `inout`, variadic and default-valued parameters. | Named as for `@Invocable`. A `nil` argument is left out, so it is `undefined` in JavaScript. Same parameters not supported. |
| Generated code | — | One parameter per Swift parameter, or one object with `arguments: .object`. | The handler gets one parameter per argument, or one object with `arguments: .object`. |
| Errors | — | A thrown error rejects the `Promise` with a `BeError` carrying the error's type and message. | An `AskError` (A.11). |

Breaking a rule is a compile-time error, except for JavaScript names repeated across a class hierarchy, which are a programming error when the class is first used.

### A.11 `@Ask` rules

| Situation | Result |
|---|---|
| No bridge: the window is not attached, the page couldn't be loaded, or it's a `WebSitePage` | Programming error. In release builds, `.protocolError`. |
| There is a bridge, but the page has not said `hello` yet | The question waits, within the timeout, and is then sent. |
| No handler is registered for the name | `.noAnswer` |
| The handler throws, or its `Promise` is rejected | `.failed(type:message:)` |
| The time limit given in `@Ask(timeout:)` expires | `.timeout`. A late answer is ignored. |
| The page navigates, the window closes, or the `Task` is cancelled | `.cancelled` |
| The answer has the wrong type, or an `answer` message is invalid | Programming error. In release builds, `.protocolError`. |

### A.12 Types

| Swift | JSON / JavaScript | Notes |
|---|---|---|
| `String` | string | |
| `Bool` | boolean | |
| `Int`, `Int64`, `UInt64`… | number | |
| `Double` | number | `NaN` and ±infinity are programming errors. |
| `Decimal` | number | Loses precision in JavaScript. For exact values, such as money, use integers in cents or `String`. |
| `enum` with a `String` `rawValue` | string | Invalid values fail during decoding. |
| `enum` with associated values | object | One key, the case's, as Swift's synthesized `Codable` writes it: `{"jammed":{"reason":"…"}}`. Values without a label are `_0`, `_1`…; a case without values is `{}`. An object with two keys fails during decoding. |
| `Optional` | `null` | A `nil` property inside a structure is left out, so it is `undefined` in JavaScript. |
| `Array`, `[String: T]`, `Codable` `struct` | array / object | |
| `Date` | ISO 8601 string | Encoded with milliseconds; decoded with or without fractional seconds. |

### A.13 Errors

| Kind of error | Examples | Debug | Release |
|---|---|---|---|
| Programming error | malformed JSON, unknown method, argument with the wrong type, missing or extra argument, repeated JavaScript name, value that cannot be represented, a question asked without a bridge, answer with the wrong type | Fatal error | Error in the log (`SDLogger`'s: the system log on Apple's platforms, swift-log or the standard output on the others), then: a `ProtocolError` reply to an invalid invocation; an invalid message without an `id` discarded; a value that can't be represented not sent; `AskError.protocolError` thrown by the `@Ask` method |
| Business error | "file not found", "permission denied" | The `@Invocable` method throws, and the `Promise` is rejected with a `BeError`. | Same |
| Message from an untrusted origin | a frame or another origin trying to talk to the backend | Ignored and logged | Same |

Error messages name the window, the method or property, the expected type and the JSON received.

### A.14 `sd-cli generate`

```text
sd-cli generate <inputs>... [-e|--emit ts|js|swift] [-r|--emit-root <directory>] [-o|--output-directory <directory>]
                [--module <name>] [--testable] [-w|--watch]
```

| Option | Meaning |
|---|---|
| `<inputs>` | Swift files and directories. A directory is read recursively, following symbolic links; only `.swift` files are read, and entries whose names start with `.`, such as `.build`, are skipped. Each real file is read once. |
| `-e`, `--emit` | `ts` for TypeScript (the default), `js` for an ES module with JSDoc types, or `swift` to emit `TestPage` extensions for every `@Exposed` window (with or without a path) into `<module>TestPages.swift` in the output directory (or the current directory if omitted). |
| `--module` | Required with `--emit swift` (and invalid otherwise): the Swift module declaring the windows; also sets the output file name (`<module>TestPages.swift`). |
| `--testable` | With `--emit swift`: emits `@testable import <module>` so a test target can access `internal` windows and types. |
| `-r`, `--emit-root` | The directory that paths starting with `/` are relative to. The default is the current directory. |
| `-o`, `--output-directory` | Writes every file into this directory, with only the file name of its path. The build-tool plugin uses it. |
| `-w`, `--watch` | Keeps running, and generates the files again whenever the inputs change, until Ctrl+C, `SIGTERM`, or the end of the process that started it (the command plugin, for example). Errors don't stop it. It exits with status 0, or 1 if an input doesn't exist when it starts. |

| `@Exposed` path | File written |
|---|---|
| none | None. The class can still be the superclass of one that has a path. |
| `"../Web/Main.ts"` | Relative to the directory of the Swift file, after resolving its symbolic links. |
| `"/Main.ts"` | Relative to the emit root. |
| any | The extension is replaced with the emitted language's, or added. Classes with the same path share the file. |

Files whose contents haven't changed aren't written again. Errors are printed as `path:line:column: error: message`, and then no file is written.

| Plugin | Use | What it does |
|---|---|---|
| `SwiftDuetGenPlugin` (build tool) | `plugins: [.plugin(name: "SwiftDuetGenPlugin", package: "SwiftDuet")]` in the target | On every build where the target's Swift files changed, generates JavaScript for its `@Exposed` classes and adds it to the root of its resource bundle, with only the file name of each path. |
| `SwiftDuetCommand` (command) | `swift package --allow-writing-to-package-directory sd-cli generate [--target <name>]... [-e ts\|js] [-r <dir>] [-w]` | Runs the generator over the chosen targets, or every target except the tests, and writes each file where its path says. The emit root is the package's directory unless `-r` gives another. |
| `SwiftDuetTestPagePlugin` (build tool) | `plugins: [.plugin(name: "SwiftDuetTestPagePlugin", package: "SwiftDuet")]` in a test target depending on `SwiftDuetTesting` | On every build where relevant Swift sources changed, runs `sd-cli generate -e swift` for the test target and each local package target it depends on (using `--testable` for dependencies) and compiles the generated `<module>TestPages.swift` files into the test target. |

| Generated for a window `W` | Contents |
|---|---|
| `W` | A frozen object with `ready`, `state` and `listen` (when there is state), `answer` (when there are questions), and one method per `@Invocable`, which returns a `Promise`. Inherited state, methods and questions are included. |
| `WState` | The state's interface. Every property is `readonly`. |
| `WAnswers` | The type of each question's handler, which returns the answer or a `Promise` of it. |
| Types | An interface or union for each structure or enum the window uses, in each file that needs it. |

| Swift | TypeScript |
|---|---|
| `String`, `Character`, `Date`, `URL`, `UUID`, `Data` | `string` |
| `Int`, `Double` and the other numeric types, `Decimal` | `number` |
| `Bool` | `boolean` |
| `Optional` | `T \| null`; a property of a structure becomes optional (`?`), because `nil` is left out |
| `Array`, `Set` | `readonly T[]` |
| `Dictionary` with `String` or `Int` keys | `{ readonly [key: string]: T }` |
| `enum` with a `String` or integer raw value | the union of its raw values |
| `enum` with associated values and synthesized `Codable` | a union of objects, one per case, whose only key is the case's and whose value holds the associated values, following `CodingKeys`; generic parameters are kept |
| `struct` or `class` with synthesized `Codable` | an interface of its stored properties, following `CodingKeys`; generic parameters are kept |
| `typealias` | the type it stands for |
| a nested type `Outer.Inner` | `OuterInner` |

Not supported, and reported as errors: types not declared in the files read, ambiguous names, enums with neither a raw value nor associated values, types with their own `encode(to:)` or `init(from:)`, dictionaries with other keys, tuples, functions, `Any` and protocols. A `@Tell` property without a type annotation needs a literal or an initializer call, such as `Model()`, as its initial value.

### A.15 Menus

| Standard item | macOS | Windows | Linux | What it does |
|---|---|---|---|---|
| `.about` | About *name* | — | — | The standard About panel, from `Info.plist`. |
| `.settings(action:)` | Settings… ⌘, (Preferences… on macOS 12) | &Settings… Ctrl+, | Pr&eferences Ctrl+, | Runs the action, as an item of the application's; only the shortcut is the platform's, and the title the standard texts'. |
| `.services` | Services ▸ | — | — | The system's services. |
| `.hide` | Hide *name* ⌘H | — | — | Hides the application. |
| `.hideOthers` | Hide Others ⌥⌘H | — | — | Hides the other applications. |
| `.showAll` | Show All | — | — | Shows the applications that were hidden. |
| `.quit` | Quit *name* ⌘Q | E&xit | &Quit Ctrl+Q | Asks to terminate, as `Desktop.shared.terminate()` does. |
| `.undo` | Undo ⌘Z | &Undo Ctrl+Z | &Undo Ctrl+Z | Undoes in the page's text. |
| `.redo` | Redo ⇧⌘Z | &Redo Ctrl+Y | &Redo Shift+Ctrl+Z | Redoes in the page's text. |
| `.cut`, `.copy`, `.paste` | Cut ⌘X, Copy ⌘C, Paste ⌘V | Cu&t Ctrl+X, &Copy Ctrl+C, &Paste Ctrl+V | Cu&t Ctrl+X, &Copy Ctrl+C, &Paste Ctrl+V | The clipboard, with the page's selection. |
| `.delete` | Delete | &Delete Del | &Delete Del | Deletes the page's selection. |
| `.selectAll` | Select All ⌘A | Select &All Ctrl+A | Select &All Ctrl+A | Selects everything in the page, or in its field. |
| `.close` | Close ⌘W | &Close Ctrl+W | &Close Ctrl+W | Asks the window to close: on macOS the key window, on Windows and Linux the one that shows the menu bar. |
| `.minimize`, `.zoom` | Minimize ⌘M, Zoom | — | — | The key window. |
| `.toggleFullScreen` | Enter Full Screen ⌃⌘F | — | — | The key window. |
| `.bringAllToFront` | Bring All to Front | — | — | The application's windows. |

The titles are those with which `StandardTexts()` starts, in English, written in its initialiser once each, with their mnemonics, which macOS leaves out, and with `#if os(…)` only for Settings and Quit, whose words differ; an application translates them, and the presets' File, Edit, Window and Help, in `Desktop.shared.standardTexts`. On macOS, the standard items send AppKit's actions along the responder chain, so they're enabled when something can do them; `.enabled(false)` disables them too. On Windows, the editing items are done by WebView2, and on Linux by WebKit's editing commands; on both, Close is disabled in a window that can't be closed.

| Preset | Menus or items | Shown |
|---|---|---|
| `MenuBar.standard` | the application menu, File with Close, Edit and Window | On Windows and Linux, File and Edit. |
| `Menu.application` | About, Services, Hide, Hide Others, Show All, Quit | Only on macOS, as the first menu, with the application's name. |
| `Menu.edit` | Undo, Redo, Cut, Copy, Paste, Delete, Select All | On every platform. |
| `Menu.window` | Minimize, Zoom, Bring All to Front, and the windows, which macOS lists | Only on macOS. |
| `Menu.help(_:_:)` | the items given | On every platform; on macOS, with a field that searches the help and the menus. |

| Menu bar | macOS | Windows and Linux |
|---|---|---|
| A window's (`Window.menuBar`) | At the top of the screen while the window is the main one. A panel's is never shown. | In the window, below its title bar. A window without a frame doesn't show it, but its shortcuts work. |
| The application's (`DesktopDelegate.menuBar`) | At the top of the screen when the main window has none. | In the window attached when no other was, if it has none of its own, again if it's attached again; its shortcuts only there. |

| Modifier | macOS | Windows and Linux |
|---|---|---|
| `.command` | ⌘ | Ctrl |
| `.shift` | ⇧ | Shift |
| `.option` | ⌥ | Alt |
| `.control` | ⌃ | Ctrl |

| Shortcut | Reaches |
|---|---|
| Of an item of the application's, or of a standard item that doesn't edit | The menu, before the page, which doesn't receive the key. |
| Of an editing item (Undo, Redo, Cut, Copy, Paste, Delete, Select All) | The page first, and then the webview, as in a browser. |
| Of a disabled item | The page. |

| Programming error | Then |
|---|---|
| A letter in uppercase | It's taken in lowercase. |
| A character that isn't a key, such as a space | The shortcut is left out. |
| A shortcut that reaches the menu first without `.command`, `.control` or `.option`, other than a function key | The shortcut is left out. |
| A function key other than F1–F12 | The shortcut is left out. |
| A shortcut that another item of the menu bar has | The later item's is left out. |
| `updateMenuBar()` while `menuBar` is being read | Nothing is done. |
