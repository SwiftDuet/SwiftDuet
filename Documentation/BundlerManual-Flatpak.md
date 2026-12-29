# sd-cli bundle — Flatpak

This annex to the [user manual of sd-cli bundle](BundlerManual.md) is about `Flatpak`, the key of `LinuxElfFolder` with which `sd-cli bundle` makes a Flatpak: an application that people install on any distribution, with the versions of GTK and WebKitGTK that it needs, and that runs in a sandbox. The other keys of `LinuxElfFolder` are in section 4.4 of the manual.

## 1. `Flatpak`

`Flatpak` puts the application's files in the tree that Flatpak wants, and writes the manifest with which `flatpak-builder` makes the Flatpak. With `FileName`, sd-cli bundle also makes it, in a single file.

| Key | Default | Meaning |
|---|---|---|
| `FileName` | only the manifest | The name in the output directory of the single file that people install, such as `UUIDBar.flatpak`. |
| `RuntimeVersion` | `51` | The version of GNOME's runtime, `org.gnome.Platform`, which has GTK and WebKitGTK. |
| `Branch` | `stable` | The Flatpak's branch, by which an installation tells apart versions of the same application, such as `stable` and `beta`. |
| `Permissions` | | A list of what the application reaches outside its sandbox: `Network`, `StatusItems` and `Audio` (section 2). |
| `FinishArguments` | | A list of options of `flatpak build-finish`, for any other permission, such as `[--filesystem=xdg-download]`. They go after the others. |
| `MetaInfo` | | The AppStream file that describes the application, with its summary, its screenshots and its releases, installed as `<AppID>.metainfo.xml`. Stores show it, and Flathub requires it; without it, there's a warning. Its `<id>` must be the `AppID`. |

```yaml
"Release: Linux":
  AppID: org.swiftduet.uuidbar
  LinuxElfFolder:
    Categories: [Utility]
    Flatpak:
      FileName: UUIDBar.flatpak
      Permissions: [Network, StatusItems]
      MetaInfo: Linux/metainfo.xml
```

The output directory gets:

```text
Distributables/
    org.swiftduet.uuidbar.yml      the manifest
    org.swiftduet.uuidbar/         what the manifest installs
        bin/UUIDBar                    a link to the executable
        lib/org.swiftduet.uuidbar/     the executable, the libraries and the resource bundles
        share/applications/            the .desktop file
        share/icons/, share/mime/      the icons and the document types
        share/metainfo/                MetaInfo
        share/licenses/org.swiftduet.uuidbar/
    UUIDBar.flatpak                with FileName
```

Without `--force`, it's an error if any of them is already there. With it, sd-cli bundle makes the directory with the files again from nothing, so keep nothing of yours in it.

- **The identifier:** Flatpak takes an `AppID` with three parts at least, of ASCII letters, digits and `_`, none starting with a digit, and with `-` only in the last. `Desktop.shared.applicationID` must be the same, as it is when it comes from `AppIdentity.appID` (section 8 of the manual).
- **`Packaging`:** `copy` or `static`, since the runtime doesn't have Swift's libraries. `TapeArchive` isn't allowed, because a Flatpak is compressed already.
- **Documents:** the icons of `DocumentTypes` get names that start with the `AppID`, without which Flatpak doesn't show them to the desktop. The `FreeDesktopIcon` of a type with `Declaration: System` is left out, with a warning.
- **The architecture** is that of the computer that runs sd-cli bundle.

## 2. The sandbox

Every application gets what a window needs: Wayland, or X11 where there's no Wayland, and the graphics card. The rest is up to `Permissions`:

| Permission | What needs it | Option |
|---|---|---|
| `Network` | Pages of other sites, requests made from Swift or from a page, and `LoopbackRedirect`. | `--share=network` |
| `StatusItems` | `StatusItem`. Without it, `StatusItem.isAvailable` is `false`. | `--talk-name=org.kde.StatusNotifierWatcher` |
| `Audio` | The sound of pages. | `--socket=pulseaudio` |

These need no permission, because they go through the desktop's portals:

- **Notifications.** The desktop gets a copy of the image, in the middle of a transparent square. As outside a Flatpak, a click reaches the application only while it runs.
- **Secrets.** They're kept in an encrypted file among the application's data, whose key the desktop's keyring keeps and gives only to this application. The secrets that the application stored outside the Flatpak aren't found inside it. If the user resets the keyring, the secrets are lost, and the application finds none, as on its first run.
- **Printing** with the dialog. Without it, `showsDialog(false)`, printing fails: the sandbox doesn't know the computer's printers.
- **Global hotkeys**, `Desktop.shared.globalHotkeys`, where the desktop's portal has them.
- **File dialogs, and links** opened with `Desktop.openExternally(_:)`. The application reads and writes the files that the user chooses, or opens with it from the file manager, and no others.

The user's settings and the application's other data are in `~/.var/app/<AppID>`.

## 3. The tools, and trying it

The manifest alone needs no tool. `FileName` needs `flatpak`, `flatpak-builder`, and GNOME's runtime with its SDK, which sd-cli bundle doesn't install:

```bash
sudo apt install flatpak flatpak-builder
flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak install flathub org.gnome.Platform//51 org.gnome.Sdk//51
```

With `MetaInfo`, it also needs `appstreamcli` with its `compose` command, such as Debian's `appstream` and `appstream-compose`. sd-cli bundle checks all of them before building.

To install the single file and run it:

```bash
flatpak install --user UUIDBar.flatpak
flatpak run org.swiftduet.uuidbar
```

It says where to get the runtime, Flathub, so whoever installs it needs nothing else. To make and install the Flatpak from the manifest alone:

```bash
cd Distributables
flatpak-builder --user --install --force-clean Build org.swiftduet.uuidbar.yml
```

The executable is built on this computer, against its C library, and one newer than the runtime's would stop the application as it starts. So the manifest's last command checks, in the runtime's SDK, that every library is there and is new enough, and stops `flatpak-builder` if one isn't. Then use a newer `RuntimeVersion`, or build on an older distribution.

## 4. Flathub

The manifest is a starting point for Flathub, not something to submit as it is: it installs an executable that's already built, and Flathub expects an open-source application to be built from its source, on its own servers, without access to the network while it builds. There, the source of the module becomes the application's repository, its commands become those that build it, with the Swift toolchain, and the packages it depends on are listed as sources too. The permissions, the runtime and `MetaInfo` stay the same.

## 5. Errors

| Error | What to do |
|---|---|
| `… AppID is …, which can't identify a Flatpak` | Change `AppID`, and `Desktop.shared.applicationID` with it, as section 1 says. An application already published under the old one loses its settings and secrets, which are kept by identifier. |
| `… has Flatpak and Packaging: …`, `… has Flatpak and TapeArchive` | Use `Packaging: copy` or `static`, and no `TapeArchive`, in the profile of the Flatpak. |
| `… Flatpak.FileName needs GNOME's runtime and its SDK, which aren't installed: …` | Run the command that the message gives. |
| `… Flatpak.MetaInfo needs appstreamcli compose` | Install your distribution's package of it, such as `appstream-compose`. |
| `… lacks the libraries above, or has older ones than the system that built the application` | It's in `flatpak-builder`'s output, after the list of `ldd`: use a newer `RuntimeVersion`, or build on an older distribution (section 3). |
| `… makes a Flatpak without MetaInfo` (a warning) | Write an AppStream file, if the application goes to a store. |
| `… FreeDesktopIcon is left out of the Flatpak …` (a warning) | Only a type that the application declares can have an icon (section 1). |
