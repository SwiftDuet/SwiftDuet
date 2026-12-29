# Contributing to SwiftDuet

Contributions are welcome: a bug report, an idea, a clearer explanation in the documentation, or code. This guide explains how we work.

Before you send code, read [Rights and licence](#rights-and-licence): the rights to your code pass to Rui Nelson Carneiro, who holds SwiftDuet's copyright.

## Bugs and ideas

Open an [issue](https://github.com/SwiftDuet/SwiftDuet/issues). For a bug, say which version of SwiftDuet you use, on which platform, what you did, what you expected, and what happened instead. A few lines of code that show the problem help a lot.

For a large change, or a change to the public API, open an issue before you write the code, so that we can talk about the design first. Remember that we keep the main framework to [what's essential](README.md#what-swiftduet-isnt).

Create App Assistant and the sample apps are in [repositories of their own](https://github.com/SwiftDuet), with their own issues.

## Getting the code

You need the same as to [use SwiftDuet in a package](README.md#i-want-to-use-swiftduet-in-my-swift-package): Swift 6.4 and, on Linux, GTK and WebKitGTK. Fork the repository on GitHub, and then:

```bash
git clone https://github.com/<your user name>/SwiftDuet.git
cd SwiftDuet
git config core.hooksPath Scripts/Hooks
swift build
```

The `git config` line turns on the project's commit hook, which needs Python 3. It stops a commit that gives a target two Swift files with the same name, which Swift doesn't allow.

## Finding your way

- [ArchitectureDesign.md](Documentation/ArchitectureDesign.md) explains how SwiftDuet works, and the ideas behind it. Read it before you change the design.
- [Decisions.md](Documentation/Decisions.md) has the alternatives that we discarded, with the reasons, and the questions that are still open.
- [CLAUDE.md](CLAUDE.md) says what each directory is for, and has all the project's rules in detail. It's written for Claude Code, but it's useful to people too.

## Trying your changes

```bash
swift test --skip DesktopTests   # the tests that don't need a screen, as CI runs them
swift test                       # all the tests, including those that use your screen
swift run Lab                  # the lab, an application to try the features by hand
```

To try your changes in an application of your own, run this in its directory:

```bash
swift package edit SwiftDuet --path <the directory of your copy of SwiftDuet>
```

When you finish, `swift package unedit SwiftDuet` goes back to the published version.

Swift builds SwiftDuet only for the platform that you're on, but you don't need to have all three: CI builds and tests each pull request on macOS, Windows and Linux, unless all its commits are `docs:` or `style:` ones.

## Writing code

- **Format the files that you change** with [SwiftFormat](https://github.com/nicklockwood/SwiftFormat): `swiftformat <files>`. It finds the project's options in `.swiftformat`.
- **Write tests**, with Swift Testing. Tests that need a screen, or that use `Desktop.shared`, go in `DesktopTests`. Tests for one platform only go in `MacTests`, `WindowsTests` or `LinuxTests`. The others go with the tests of the part that you change, such as `SwiftDuetTests`.
- **Write documentation**, in British English. Every public declaration needs a full explanation, with examples where they help. Every other function needs at least one `///` line.
- **Keep each platform's code apart.** Only the directories in `Sources/SwiftDuet/Platforms` can use AppKit, WebKit, GTK, WebKitGTK or our layer over Windows. A feature for all the platforms needs code in the directories of each one.
- **Use only public APIs.** Code that needs Apple's private APIs goes behind the `ApplePrivateAPIs` trait, which is off by default, because the App Store doesn't allow them. On Windows, code that needs undocumented functions goes behind the `WindowsUndocumentedAPIs` trait, which is on by default, and SwiftDuet must also work without it.
- **Report mistakes in the application's code with `programmingError()`.** For SwiftDuet's own messages, use `SDLogger.swiftDuet`, never `print`.
- **Change the page's runtime in `Sources/BeScript/be.js`**, never in `BeScript.swift`. Then run `Sources/BeScript/Sync.py`, which makes one from the other. It needs Python 3 and [Bun](https://bun.sh).
- **Keep the documents in step with the code:** the architecture, the manuals in `Documentation`, and the texts in [`Licenses`](Licenses/README.md) when a library that goes into applications is added, updated or removed. When you take a design decision, add a row to `Decisions.md`.

## Commits and pull requests

Work in a branch, and open a pull request to `main`. Say what changes and why, how you tested it, and on which platforms.

Commit messages and the titles of pull requests follow [Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/), `type(scope): summary`. For example:

```text
feat: add MenuItem.settings, with each platform's title and shortcut
feat(macos): support macOS 13
```

- **The type** is `feat`, `fix`, `docs`, `refactor`, `perf`, `test`, `build`, `ci`, `style`, `chore` or `revert`.
- **The scope** is optional, and names the part that changes: `sd-cli`, `generate`, `cassette`, `bundle`, `bridge`, `macos`, `windows` or `linux`.
- **The summary** is in English and in the imperative, starts in lower case, and has no full stop.
- **A change that breaks the public API** takes a `!` before the colon, and a `BREAKING CHANGE:` footer that says what applications must change.

We usually squash a pull request into a single commit, with its title as the message. Don't change SwiftDuet's version: that's part of making a release.

## Rights and licence

When you contribute code to SwiftDuet, you transfer all the rights to that code, including copyright and patents, to Rui Nelson Carneiro, who holds SwiftDuet's [copyright](LICENSE). If the law doesn't allow one of these rights to be transferred in this way, you give Rui Nelson Carneiro a permanent, worldwide and free licence to use it in any way, and to license it to others.

SwiftDuet publishes your code under the same licence as the rest, the [MIT License](LICENSE), so you can still use it, as anyone can.

Send only code whose rights are yours to transfer. If you wrote it at work, for example, they may belong to your employer.
