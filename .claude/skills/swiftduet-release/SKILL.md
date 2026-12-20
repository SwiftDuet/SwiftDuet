---
name: swiftduet-release
description: Release a new version of SwiftDuet - write its GitHub release notes in the project's format (Thank You, Breaking Changes And Migration Guide!, What's New, Fixed, Other) as a draft, then launch it - set the version with SetVersion.sh, verify skills with CheckSkills.py, merge the version PR after CI, tag, publish the release, and (when present) push ../Learn and commit the meta-repo's submodule pointers. Use it whenever the user wants to release, launch, ship, tag or publish a SwiftDuet version (such as "launch 1.0.2", "let's do 1.1.0", "prepare the release"), or to write, draft or update SwiftDuet's release notes or migration guide, even if they don't say "release notes".
metadata:
  internal: true
---

# Releasing SwiftDuet

A release has two parts, and the user often asks for them in separate turns:

1. **Notes**: read what changed since the last release, write the release notes, and put them on GitHub as a **draft** release. Nothing is public yet.
2. **Launch**: set the version, verify public skills, merge the version PR after CI, tag it, publish the draft, and—when present beside this checkout—push `../Learn` and commit the enclosing meta-repo's pointers.

If the user asks only for the notes, stop after the draft. If they ask to launch and there's no draft yet, write the notes first, give the user the draft's link and get their OK before going on: the notes are what people read to migrate, so the user reviews them before they're public.

Run every command here from `SwiftDuet`'s root, and every path is from there. When the session starts in the meta-repo (whose `.claude/skills` links to this skill), `cd SwiftDuet` first: `git` and `gh` there would act on the meta-repo, `SwiftDuet/MetaRepo`, and tag or draft the release in it. Follow `CLAUDE.md` (Conventional Commits everywhere; end commit messages and PR bodies with the attribution the session asks for). If this checkout is a submodule inside the meta-repo, follow its `CLAUDE.md` too (never make a branch in the meta-repo).

## Part 1: The notes

### Gather the changes

```bash
git fetch --tags origin && git switch main && git pull --ff-only
git tag --sort=-v:refname | head -3          # the last release, X.Y.Z without a v
git log --format='%h %an <%ae> | %s' <last>..origin/main
git log --format='%H%n%s%n%b%n----' <last>..origin/main   # bodies: squashed PRs list their own commits
gh pr list --state merged --base main --search "merged:>=<date of last tag>" --json number,title,author
```

Read every commit body: a squashed PR such as "fix: the bugs found by the audit" holds dozens of separate fixes in its body, and those are what the notes list. Read the diff of a change when its message doesn't say what a user of SwiftDuet would see.

Check for anything that isn't merged yet but may be meant for this release (`git branch -a --no-merged main`, open PRs) and ask the user about it.

### Decide what is breaking

Look for:

- `!` before the colon, or a `BREAKING CHANGE:` footer.
- Changed or removed `public` and `open` declarations: `git diff <last>..origin/main -- Sources Package.swift | grep -E '^[-+].*\b(public|open) '` finds the lines to look at; read the diff around them, since a declaration can span several lines. Ignore `swiftDuetVersion`, which every release changes, and `Lab`, which is a test app.
- Changes in what an app's web page calls (`Sources/BeScript/be.js`), in `sd-cli`'s commands and options, in `Distribute.yaml`, in the cassette format's version, in `Package.swift`'s products, traits or minimum platforms.

A change of behaviour that only makes SwiftDuet correct or stricter, with no API change, is a fix, not a breaking change: the user decided so for 1.0.1, where cassette packing started refusing some file names and recording MIME types differently. List such a fix under Fixed with a short note on what an app might now see, such as "use `--mime` for it". When you can't tell whether something is breaking, ask the user rather than guess.

The version follows SemVer: a breaking change means a new major version, a new feature a new minor one, only fixes a new patch. If the version the user gives doesn't match, say so.

### Ask before writing

Ask, in one message, only what you can't settle yourself:

- The version title, if the user didn't give one. Propose one: two or three words that sum the release up, such as `Audit Fixes`.
- Any change you're unsure is breaking.
- Unmerged work that may belong in the release.

### Write them

Title: `X.Y.Z - Version Title`, with the first letter of the title capitalised, such as `1.0.1 - Audit Fixes`.

The body has these sections, in this order, each a `##` heading with a bullet list. **Leave out a section that would be empty**, heading included.

1. **`## Thank You`**: each external contributor and what they contributed: `- @login: what they did (#PR)`. External means anyone but the user (Rui Nelson, GitHub `RuiNelson`). AI co-authors in `Co-authored-by:` trailers, such as Claude, aren't contributors.
2. **`## Breaking Changes And Migration Guide!`**: the most important section, because it's what people, or their AI tools, follow to update an app. One bullet per breaking change: what changed and why in a sentence or two, then the code before and after, then anything else the migration needs. Every breaking change gets before and after code, even a rename.
3. **`## What's New`**: new features, each with the API that brings it in backticks.
4. **`## Fixed`**: the bugs fixed.
5. **`## Other`**: documentation, CI, scripts and the like. Not exhaustive: a few bullets on what a user or contributor would care about.

How to write them:

- Plain, clear English for engineers, no frills: no marketing, no emoji, no "we're excited".
- Say what a user of SwiftDuet sees, not how the code changed. "A window closes only on the answer to the close request of its current attachment", not "check the attachment's request ID in `Window.close`".
- Name public API in backticks, as an app writes it: `be.listen`, `WindowPosition.beside(_:_:spacing:)`, `sd-cli cassette`.
- A fix for one platform starts with its name: `macOS:`, `Linux:`, `Windows:`.
- When there are many fixes, group them under `###` headings by area (for 1.0.1: Bridge, Windows, Status items, Menus and shortcuts, Printing, Cassettes, Other), and merge fixes that are closely related into one bullet. With only a few, keep one flat list.
- Leave out changes a user can't see, such as refactors and formatting.

A breaking change looks like this (the API here is only an illustration):

````markdown
## Breaking Changes And Migration Guide!

- **`Window.position` is now `Window.placement`**, because it also holds the window's screen. Rename it wherever you set or read it.

  Before:

  ```swift
  window.position = .beside(main, .right)
  ```

  After:

  ```swift
  window.placement = .beside(main, .right)
  ```
````

`gh release view 1.0.1 -R SwiftDuet/SwiftDuet` shows a complete set of notes in this format, for the tone and the grouping.

### Put them on GitHub as a draft

Write the body to a file in the scratchpad, then:

```bash
gh release create X.Y.Z -R SwiftDuet/SwiftDuet --draft --target main --title "X.Y.Z - Version Title" --notes-file <file>
```

If a draft for this version exists already, update it with `gh release edit X.Y.Z -R SwiftDuet/SwiftDuet --title ... --notes-file <file>`. Until it's published, the draft's URL has `untagged-...` in it; that's normal. Give the user the link, and a short summary of the sections and of any judgement calls you made.

## Part 2: The launch

Before starting, re-read the draft (`gh release view X.Y.Z -R SwiftDuet/SwiftDuet`) and check that no commit landed on `main` since the notes were written; if one did, add it to the notes first. Also verify that `skills/` reflects any new products, traits, macros, `sd-cli` options, `Distribute.yaml` keys, or public API changes in this release.

### 1. Set the version on a branch

```bash
git switch main && git pull --ff-only
git switch -c chore/version-X.Y.Z
Scripts/SetVersion.sh X.Y.Z
Scripts/CheckSkills.py
```

`SetVersion.sh` changes the code, `README.md`, `Documentation/GeneratorManual.md`, a doc comment, `skills/swiftduet-project/SKILL.md`, and—when `../Learn` is present—the site's `swiftDuetVersion` and every example's `from:`. It exits with an error when it doesn't find the version where it expects it: fix that before going on. For a prerelease (`X.Y.Z-beta.1`) it changes only the code, and `../Learn` stays as it is.

Commit only `SwiftDuet`'s change here, and open a PR:

```bash
git commit -am "chore: set the version to X.Y.Z"   # plus the attribution trailer
git push -u origin chore/version-X.Y.Z
gh pr create --base main --title "chore: set the version to X.Y.Z" --body "..."
```

If `../Learn` is present and changed (non-prerelease), commit its change on `Learn`'s `main`, but **don't push it yet**: its examples depend on `from: "X.Y.Z"`, which can't resolve until the tag exists, and pushing `Learn` publishes the website.

```bash
(cd ../Learn && git add Examples FrontendSource/src/site.ts && git commit -m "chore: depend on SwiftDuet X.Y.Z")
```

### 2. Wait for CI, then merge

SwiftDuet's CI (`.github/workflows/CI.yml`) is one check suite with jobs for macOS, Linux and Windows, and takes about ten minutes. Wait for it with an event in the background, not by polling:

```bash
gh event listen --resource <PR url> --event com.github.pull_request.check_suite.status.changed.v1 --jq .data.conclusion --timeout 90m; gh pr checks <number>
```

If any check fails, stop: tell the user which one and why, and don't merge. If all pass:

```bash
gh pr merge <number> --squash --delete-branch
git switch main && git pull --ff-only && git branch -D chore/version-X.Y.Z
Scripts/SetVersion.sh            # prints X.Y.Z
```

### 3. Tag and publish

Tag the merge commit yourself, so that the tag is on the commit that sets the version whatever lands on `main` later. Tags are lightweight, with no `v`:

```bash
git tag X.Y.Z <merge commit> && git push origin X.Y.Z
gh release edit X.Y.Z -R SwiftDuet/SwiftDuet --draft=false --latest   # a prerelease: --prerelease instead of --latest
gh release list -R SwiftDuet/SwiftDuet --limit 2                       # X.Y.Z is Latest and not a draft
```

Publishing a release that isn't a prerelease runs `Documentation.yml`, which publishes the DocC documentation on GitHub Pages.

### 4. Push `../Learn` (when present, non-prerelease)

Check that an example resolves the new version, then push. The push runs `Site.yml`, which publishes <https://swiftduet.github.io>.

```bash
(cd ../Learn/Examples/Hello && swift package update && grep -A6 '"swiftduet"' Package.resolved | grep version)   # X.Y.Z
(cd ../Learn && git push origin main)
```

`Package.resolved` is ignored in `Learn`, so updating it changes nothing to commit.

### 5. Commit the meta-repo's pointers (when inside the meta-repo)

From the meta-repo's root (`..`), on `main`:

```bash
(cd .. && git add SwiftDuet Learn && git diff --cached --submodule=log)   # the submodule commits this brings in
(cd .. && git commit -m "<type>: release SwiftDuet X.Y.Z, and depend on it in Learn")
```

The type is that of the most significant commit the pointers bring in (`feat` over `fix` over the rest), and there's no scope, since two pointers move. For 1.0.1 it was `feat`, because the SwiftDuet commits brought in included a `feat(release)`. Ask the user before pushing the meta-repo: they push it when they say so.

### 6. Report

Tell the user: the release's URL, the tag and its commit, the PR, whether `Learn` was pushed, and (if applicable) the meta-repo commit and whether it's pushed. Check that the Documentation and Site runs ended well (`gh run list -R SwiftDuet/SwiftDuet --workflow Documentation.yml --limit 1`, `gh run list -R SwiftDuet/SwiftDuet.github.io --workflow Site.yml --limit 1`) and say so, or say they're still running.

For a new major version, also tell the user that the sample apps, `Tools/CreateAppAssistant` and `Benchmarks/TriBenchmark` depend on `from: "<old major>.0.0"` and won't take it until their `Package.swift` is raised. A minor or patch release reaches them on their next `swift package update`.
