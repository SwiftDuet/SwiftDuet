# sd-cli bundle — User Manual

`sd-cli bundle` turns a SwiftDuet application into something to distribute. It reads the package's `Package.swift` and a configuration file, `Distribute.yaml`, builds the product with the Swift toolchain, and puts the executable, the dynamic libraries it links, its resource bundles, its icon and SwiftDuet's licences where the platform expects them, with the application's identity: its ID, its name and its version. This manual explains the configuration file, its profiles and keys, how to run the tool, and what its errors mean.

sd-cli bundle makes application bundles for macOS, and folders for Windows and Linux, and packs them into a zip or a tar if you ask. On macOS, it also signs and notarises the bundle, puts it in a disk image or, for the App Store, in an installer package, and checks it against Apple's rules, as the annex [BundlerManual-AppleCompliance.md](BundlerManual-AppleCompliance.md) explains. On Windows, it signs the executable and its DLLs, as the annex [BundlerManual-MicrosoftCompliance.md](BundlerManual-MicrosoftCompliance.md) explains. On Linux, it also makes a Flatpak, as the annex [BundlerManual-Flatpak.md](BundlerManual-Flatpak.md) explains. Installers for Windows, the packages of Linux's distributions, Homebrew and winget come later.

## 1. What it does

`swift run` starts an application without an identity: on macOS, it has no bundle, so it has no icon, no name other than the executable's, no version in its About panel, and its user defaults go to a domain named after the executable. sd-cli bundle makes the bundle:

```text
UUIDBar.app/Contents/
    Info.plist                     the ID, the name, the version, the icon, the keys you add
    PkgInfo
    MacOS/UUIDBar                  the executable, for Apple silicon and Intel
    Frameworks/libUUIDModel.dylib  the dynamic libraries of the build that it links
    Resources/
        UUIDBar_UUIDBar.bundle     the resource bundles, which Bundle.module finds here
        AppIcon.icns               the icon
        Licenses/SwiftDuet.txt     the licences of what SwiftDuet brings
```

On Linux, the application has no `.desktop` file, so the desktop's menu doesn't know it, and the windows have no icon other than the one they set; the Swift libraries it loads are the toolchain's, which other machines don't have. sd-cli bundle makes a folder that runs from anywhere, in the output directory itself:

```text
Distributables/
    UUIDBar                        the executable
    libUUIDModel.so                the shared libraries of the build that it loads
    libswiftCore.so …              Swift's own libraries, with Packaging: copy
    UUIDBar_UUIDBar.bundle         the resource bundles, which Bundle.module finds beside the executable
    org.swiftduet.uuidbar.desktop  the name, the icon, the categories, the keys you add
    icons/hicolor/48x48/apps/org.swiftduet.uuidbar.png …
    mime/packages/org.swiftduet.uuidbar.xml  the document types, with DocumentTypes
    Licenses/SwiftDuet.txt         the licences of what SwiftDuet brings
```

On Windows, the executable that SwiftPM links has no icon, no version in its properties, no manifest, and opens a console window; the Swift DLLs it loads are the toolchain's, which other machines don't have. sd-cli bundle makes a folder that runs from anywhere, in the output directory itself:

```text
Distributables/
    UUIDBar.exe                    the executable, with its icon, version information and manifest
    UUIDModel.dll                  the DLLs of the build that it imports
    swiftCore.dll …                Swift's own DLLs, with Packaging: copy
    UUIDBar_UUIDBar.bundle         the resource bundles, which Bundle.module finds beside the executable
    Licenses/SwiftDuet.txt         the licences of what SwiftDuet brings
```

On macOS, the dynamic libraries are those the executable loads through `@rpath`, and those they load in turn, that are among the build's products: the products of type `.dynamic` of the packages it depends on, as dynamic libraries or frameworks. SwiftPM links a target statically when it's in the same package as the executable, even when a dynamic library product holds it, so a library that must stay dynamic goes in a package of its own. sd-cli bundle links the executable with the run-path search path `@executable_path/../Frameworks`, so that it finds them in the bundle; Swift's own libraries come with macOS.

The resource bundles go in as the build made them, without those of targets that no longer declare resources, which SwiftPM leaves in the build's directory and sd-cli bundle removes before each build, and without the `.gitignore` files that SwiftPM's `.copy` brings with a directory of resources, such as the one that keeps a directory of compiled pages empty in git.

It builds the product itself, with `swift build`, and uses only the system's tools, such as `sips` and `codesign` on macOS, the Windows SDK's `rc` on Windows, or `ldd` and ImageMagick's `magick` on Linux. Before building, it checks that every tool the profile needs is there, and stops with a message that says which are missing and how to get them.

It makes only the distributables of the platform it runs on: a `.app` on macOS, a folder on Windows and Linux. Swift doesn't cross-compile SwiftDuet's platforms, so a profile for another platform stops with an error. The architecture can be another: on macOS, an executable can hold both, and on Windows, `Architectures` makes a folder for x86_64 and another for ARM64, on a PC of either (section 4.5).

## 2. Getting started

### 2.1 The configuration file

Put `Distribute.yaml` next to `Package.swift`:

```yaml
Base:
  AppID: org.swiftduet.uuidbar
  Name: UUIDBar
  Version: 1.0.0
  Icon: Artwork/Icon/Icon.png
  Copyright: © 2026 Rui Nelson Carneiro

"Mac: Base":
  MacOSAppBundle:
    Category: public.app-category.developer-tools
    ApplicationIsAgent: true
```

The file is a dictionary of profiles. `Base` gives what every platform shares; it has no format, so it's virtual and makes nothing. `Mac` inherits everything from `Base` and adds a format, `MacOSAppBundle`, so it makes an application bundle. Usually, there's a profile for each platform.

### 2.2 Your first run

From the directory of the package, which depends on SwiftDuet:

```bash
swift run sd-cli bundle -p Mac -o Distributables
```

SwiftPM builds `sd-cli` the first time, from the version of SwiftDuet that the package uses, so there's nothing to install. Or, with the command plugin:

```bash
swift package --allow-writing-to-package-directory sd-cli bundle -p Mac -o Distributables
```

```text
Building UUIDBar: swift build -c release --product UUIDBar --arch arm64 --arch x86_64
…
Copied the resource bundle UUIDBar_UUIDBar.bundle
Made AppIcon.icns from Artwork/Icon/Icon.png
Copied the licences: SwiftDuet.txt
Made /Projects/UUIDBar/Distributables/UUIDBar.app, version 1.0.0
```

The [UUIDBar sample](SampleApps.md) has a `Distribute.yaml` with a profile for each platform.

## 3. Profiles

### 3.1 Inheritance

A profile's key is its name. A profile that inherits names its parents after a colon, separated by commas, and then the key must be in quotes, because YAML doesn't allow `: ` in a plain key:

```yaml
"Mac: Base, Release":
```

`Mac` takes the values of `Base`, then those of `Release` over them, and then its own over both. Parents can have parents of their own, to any depth; a profile that inherits from itself, through any chain, is an error.

The values merge key by key, all the way down: a dictionary in a child, such as `MacOSAppBundle` or `InfoPlist`, adds its keys to the parent's dictionary and replaces only the keys it repeats. Any other value, such as a string or a list, replaces the parent's whole:

```yaml
Base:
  MacOSAppBundle:
    Category: public.app-category.utilities
    Architectures: [arm64, x86_64]

"Mac: Base":
  MacOSAppBundle:
    Architectures: [arm64]      # Category stays; Architectures is now [arm64]
```

### 3.2 Virtual and concrete profiles

A profile with a format after inheritance, `MacOSAppBundle`, `WindowsExeFolder` or `LinuxElfFolder`, is concrete: it makes that distributable. A profile without one is virtual: it only gives values to the profiles that inherit from it, and choosing it with `-p` is an error. A concrete profile has exactly one format. The distributables made from another are dictionaries inside its format, as the archives are (section 4.7), and as the disk image and the installer package made from an application bundle are.

### 3.3 Keys

Keys are in `PascalCase`, with acronyms in capitals (`AppID`). The words a key chooses from, such as `release`, `arm64`, `PerMonitorV2` or `xz`, are written as the tables of section 4 give them. A key sd-cli bundle doesn't know, such as a misspelt one, gives a warning with the closest key it knows, and is ignored:

```text
sd-cli: warning: Mac.MacOSAppBundle.Architecture isn't a key that sd-cli bundle knows, and is ignored; did you mean Architectures?
```

A value of the wrong type, such as text where `true` or `false` goes, is an error. Paths are relative to the configuration file's directory, or to the first one's when there are several (section 3.4).

### 3.4 Several configuration files

sd-cli bundle can read more than one configuration file, one after the other, in the order the command line gives them:

```bash
swift run sd-cli bundle Package.swift Distribute.yaml Distribute2.yaml -p Mac -o Distributables
```

A later file can declare new profiles, which can inherit from those of earlier files and the other way round, and it can declare again a profile that an earlier file has. That profile keeps what the earlier files give it, and the later declaration applies over it as inheritance does: its parents first, then its own keys, merged key by key (section 3.1). So a later file adds or changes keys, or adds parents, but takes none away:

```yaml
# Distribute.yaml
"Mac: Base":
  MacOSAppBundle:
    Category: public.app-category.developer-tools

# Distribute2.yaml
Mac:
  MacOSAppBundle:
    Architectures: [arm64]      # Mac keeps Base and its Category
```

Within one file, a profile is still declared only once.

## 4. The keys of a profile

| Key | Required | Default | Meaning |
|---|---|---|---|
| `AppID` | yes | | The application's identifier, in reverse DNS: `org.example.Editor`. On macOS, `CFBundleIdentifier`, which also names the domain of the user defaults. On Windows and Linux, with `Packaging: wrappe`, the name of the directory the executable unpacks into. On Linux, the name of the `.desktop` file and of the icons. |
| `Name` | yes | | The name people see. On macOS, the bundle's name, `Name.app`, and `CFBundleName`. On Windows, the executable's `ProductName` and, by default, its `FileDescription`, which the taskbar and the Task Manager show. On Linux, the `.desktop` file's `Name`. |
| `Version` | yes | | The version, which must start with three numbers, `X.Y.Z`, and can have macros (section 5). |
| `BuildNumber` | no | | An integer. On macOS, `CFBundleVersion`; without it, `CFBundleVersion` is the whole version. On Windows, the fourth number of the executable's version, 0 without it. |
| `Product` | when the package has more than one executable | the package's only executable | The executable product to build. |
| `Configuration` | no | `release` | `release` or `debug`. |
| `Traits` | no | none besides the default traits | A list of the package's traits to enable, besides its default traits; or `all`, every trait (section 4.3). |
| `DefaultTraits` | no | `true` | Whether the package's default traits are enabled. |
| `Optimization` | no | SwiftPM's default (`speed` in `release`, `none` in `debug`) | Compiler optimisation level: `none`, `speed`, `size` or `unchecked` (section 4.8). |
| `DeadStrip` | no | `true` in `release`, `false` in `debug` | Whether the linker strips unused code (section 4.8). |
| `CrossModuleOptimization` | no | `false` | Whether Swift specialises and inlines across module boundaries (`-cross-module-optimization`). |
| `LTO` | no | `none` | Link-time optimisation: `none`, `thin` or `full` (section 4.8). |
| `Defines` | no | | A list of compilation condition names, such as `[APP_STORE, BETA]`, passed with `-D` to Swift, C and C++. |
| `DebugSymbols` | no | SwiftPM's default | How debug symbols are handled: `embedded`, `separate` or `none` (section 4.8). |
| `ScrubBuildPaths` | no | `true` in `release`, `false` in `debug` | Whether local package source paths are scrubbed from compiled binaries (section 4.8). |
| `Sanitizers` | no | | A list of runtime sanitisers for `--sanitize`: `address`, `thread` or `undefined` (section 4.8). |
| `SwiftFlags`, `CFlags`, `CxxFlags`, `LinkerFlags` | no | | Lists of extra flags wrapped automatically with `-Xswiftc`, `-Xcc`, `-Xcxx` and `-Xlinker` (section 4.8). |
| `MacOSBuilding`, `LinuxBuilding`, `WindowsBuilding` | no | | Platform-specific compiler and linker options, independent of the distributable format (section 4.8). |
| `SwiftBuildFlags` | no | | A list of other raw arguments for `swift build`, appended last. |
| `Icon` | no | the system's generic icon | A PNG, from which each format makes its icon (section 6). |
| `Copyright` | no | | The copyright notice. On macOS, `NSHumanReadableCopyright`, which the About panel shows. On Windows, the executable's `LegalCopyright`. |
| `URLSchemes` | no | | A list of the schemes of the URLs that the application opens, such as `[myapp]` for `myapp://callback`: an ASCII letter followed by ASCII letters, digits, `+`, `-` and `.`, and not `http`, `https`, `file` or `mailto`. On macOS, `CFBundleURLTypes` in `Info.plist`; on Linux, `x-scheme-handler/<scheme>` in the `.desktop` file's `MimeType`, with `%U` in `Exec`. Windows has no file that declares them, except the manifest of an `MSIX` package, which sd-cli bundle writes: outside one, the application registers them as it runs, from `Desktop.shared.urlSchemes`, which `AppIdentity.urlSchemes` gives it (section 8). |
| `DocumentTypes` | no | | A list of the types of the documents that the application opens, each a dictionary: see below. |
| `Licenses` | no | SwiftDuet's licences, and nothing else | Which licences go with the application: SwiftDuet's, and the files and directories you name (section 7). A dictionary, or `true` or `false` for `SwiftDuetLicenses`. |
| `MacOSAppBundle` | one format | | An application bundle for macOS (section 4.1). |
| `WindowsExeFolder` | one format | | A folder with the executable for Windows (section 4.5). |
| `LinuxElfFolder` | one format | | A folder with the executable for Linux (section 4.4). |

`DocumentTypes` associates files with the application, so that opening one, with a double click for example, reaches the delegate's `open(urls:)`:

```yaml
Base:
  DocumentTypes:
    - Name: Vending Machine Document
      Extensions: [vending]
      UTI: org.example.vending
      MIMEType: application/x-vending
      Declaration: Exported
      Icon: Artwork/Document.png
```

| Key | Required | Default | Meaning |
|---|---|---|---|
| `Name` | yes | | The type's name, as people see it. |
| `Extensions` | yes | | A list of file name extensions, without dots, wildcards or spaces, such as `[jpg, jpeg]`. Two types can't have the same one. |
| `UTI` | on macOS | | The uniform type identifier by which macOS knows the type, such as `org.example.vending` or `public.png`. It isn't derived from `MIMEType`, nor the other way round. |
| `MIMEType` | on Linux | | The MIME type by which Linux knows the type, such as `application/x-vending` or `image/png`. |
| `Declaration` | yes | | Whose type it is: `Exported`, the application's own format; `Imported`, another application's, which may not be installed; or `System`, one that the system already knows, which is only referred to. An `Exported` or `Imported` `UTI` can't start with `public.`, `dyn.` or `com.apple.`, which are Apple's. |
| `ConformsTo` | no | `[public.data, public.content]` | The identifiers of the types that this one conforms to, on macOS, when it's `Exported` or `Imported`. |
| `Role` | no | `Editor` | What the application does with the documents, on macOS: `Editor` or `Viewer`. |
| `Icon` | no | the system's icon for documents | A PNG, from which each format makes the documents' icon (section 6). |
| `MacOSIcon`, `WindowsIcon`, `FreeDesktopIcon` | no | `Icon` | The documents' icon on one platform, which replaces `Icon` there (section 6). |

A profile's list replaces its parent's, as every list does. Each platform takes from it what it needs:

- On macOS, `CFBundleDocumentTypes` in `Info.plist`, with the rank `Owner` for an `Exported` type and `Default` for the others, and `UTExportedTypeDeclarations` or `UTImportedTypeDeclarations`.
- On Linux, the MIME types in the `.desktop` file's `MimeType`, with `%U` in `Exec`, and, for the `Exported` and `Imported` types, `mime/packages/<AppID>.xml`, for freedesktop.org's shared MIME-info database. They take effect once installed: the `.desktop` file in `~/.local/share/applications`, the XML in `~/.local/share/mime/packages`, followed by `update-mime-database ~/.local/share/mime`, and the icons, `icons/hicolor`, in `~/.local/share/icons`.
- Windows has no file that declares them, except the manifest of an `MSIX` package, which sd-cli bundle writes: outside one, the application registers them as it runs, from `Desktop.shared.documentTypes`, which `AppIdentity.documentTypes` gives it (section 8). An extension that no application has opens with this one; for any other, the application appears in "Open with", and the user chooses.

### 4.1 `MacOSAppBundle`

| Key | Default | Meaning |
|---|---|---|
| `AppIcon` | | An icon made with Icon Composer, a `.icon` file, compiled with Xcode's `actool` into `Assets.car`, with an `.icns` for older versions of macOS. It wins over `Icns` and `Icon`. |
| `Icns` | | An `.icns` file. It wins over `Icon`. |
| `ExecutableName` | the product's name | The executable's name in `Contents/MacOS`. |
| `Architectures` | `[arm64, x86_64]` | `arm64`, `x86_64` or both, a universal executable. |
| `MinimumSystemVersion` | the macOS platform of the package's `Package.swift`, or else that of the SwiftDuet it depends on | `LSMinimumSystemVersion`, and the oldest macOS for which `actool` compiles `AppIcon`. Must be numeric (such as `13.0`) and no older than `Package.swift`'s macOS platform. |
| `Category` | | The App Store's category, `LSApplicationCategoryType`, such as `public.app-category.productivity`. |
| `ApplicationIsAgent` | | `LSUIElement`: with `true`, the application has no icon in the Dock from the moment it starts. SwiftDuet shows the icon when the application runs unless `Desktop.shared.showsDockIcon` is `false`, so set that too. |
| `ApplicationProhibitsMultipleInstances` | | `LSMultipleInstancesProhibited`: with `true`, the application can't be open more than once at the same time, not even by different users. |
| `DefaultLocalization` | `en` | `CFBundleDevelopmentRegion`, the language of the application by default, such as `pt`. |
| `Localizations` | | `CFBundleLocalizations`, a list of the languages that the application supports without an `.lproj` directory for each, such as `[en, pt]`. |
| `SupportsAutomaticTermination` | | `NSSupportsAutomaticTermination`: with `true`, macOS may terminate the application while it's idle, to reclaim memory. |
| `SupportsSuddenTermination` | | `NSSupportsSuddenTermination`: with `true`, macOS may kill the application when the user logs out or shuts down, without asking its windows or its delegate, whose `willTerminate()` isn't called. |
| `AppTransportSecuritySettings` | | `NSAppTransportSecurity`, a dictionary of exceptions to App Transport Security, below. |
| `InfoPlist` | | A dictionary of keys for `Info.plist`, which go over those sd-cli bundle writes. YAML's strings, numbers, Booleans, lists and dictionaries become the property list's. |
| `Distribution` | `Internal` | How the application reaches its users: `Internal`, `DeveloperID` or `AppStore`, which decides what the profile needs and how strict the compliance check is ([BundlerManual-AppleCompliance.md](BundlerManual-AppleCompliance.md), section 1). |
| `Capabilities` | none | What the application needs from the system, the App Sandbox, the network, files, devices, personal information, from which sd-cli bundle writes the entitlements and the usage descriptions ([BundlerManual-AppleCompliance.md](BundlerManual-AppleCompliance.md), section 2). |
| `PrivacyManifest` | SwiftDuet's declarations only | The application's privacy manifest, a dictionary or a file, merged with SwiftDuet's into `Contents/Resources/PrivacyInfo.xcprivacy` ([BundlerManual-AppleCompliance.md](BundlerManual-AppleCompliance.md), section 3). |
| `Signature` | not signed | How to sign the bundle, with its entitlements and provisioning profile ([BundlerManual-AppleCompliance.md](BundlerManual-AppleCompliance.md), section 4). |
| `Notarization` | not notarised | How to notarise the signed bundle ([BundlerManual-AppleCompliance.md](BundlerManual-AppleCompliance.md), section 5). |
| `DiskImage` | none | A disk image that holds the finished bundle, which the output directory holds instead of it ([BundlerManual-AppleCompliance.md](BundlerManual-AppleCompliance.md), section 6). |
| `InstallerPackage` | none | An installer package for the App Store that holds the finished bundle, which the output directory holds instead of it ([BundlerManual-AppleCompliance.md](BundlerManual-AppleCompliance.md), section 7). |
| `ZipArchive` | not archived | A zip into which the finished bundle, or its disk image or installer package, is packed, which the output directory holds instead of it (section 4.7). |

sd-cli bundle writes these keys in `Info.plist`: `CFBundleIdentifier`, `CFBundleName`, `CFBundleDisplayName`, `CFBundleExecutable`, `CFBundlePackageType` (`APPL`), `CFBundleShortVersionString`, `CFBundleVersion`, `CFBundleDevelopmentRegion` (`en`, or `DefaultLocalization`), `CFBundleInfoDictionaryVersion`, `LSMinimumSystemVersion`, `NSHighResolutionCapable`, `NSPrincipalClass` (`NSApplication`), and, when the profile gives them, `NSHumanReadableCopyright`, `LSApplicationCategoryType`, `LSUIElement`, `LSMultipleInstancesProhibited`, `CFBundleLocalizations`, `NSSupportsAutomaticTermination`, `NSSupportsSuddenTermination`, `NSAppTransportSecurity`, `CFBundleIconFile`, `CFBundleIconName`, `CFBundleURLTypes`, with one type named after the `AppID` that has the `URLSchemes`, and `CFBundleDocumentTypes`, `UTExportedTypeDeclarations` and `UTImportedTypeDeclarations`, from `DocumentTypes`. `InfoPlist` adds keys and replaces any of them, whole, with the dictionaries that they hold:

```yaml
MacOSAppBundle:
  InfoPlist:
    LSEnvironment:
      EXAMPLE_MODE: demo
```

App Transport Security blocks the connections that don't use HTTPS. `AppTransportSecuritySettings` makes exceptions to it; prefer the narrowest that does the job:

| Key | Meaning |
|---|---|
| `AllowsLocalNetworking` | `NSAllowsLocalNetworking`: resources of the local network can load. |
| `ExceptionDomains` | `NSExceptionDomains`: a dictionary of domains, each with its settings under Apple's own keys, such as `NSIncludesSubdomains` and `NSExceptionAllowsInsecureHTTPLoads`. |
| `AllowArbitraryLoadsInWebContent` | `NSAllowsArbitraryLoadsInWebContent`: no restrictions for the pages in webviews. |
| `AllowsArbitraryLoadsForMedia` | `NSAllowsArbitraryLoadsForMedia`: no restrictions for the media that AV Foundation loads. |
| `AllowArbitraryLoads` | `NSAllowsArbitraryLoads`: no restrictions for any connection of the application, except to the domains of `ExceptionDomains`. |

```yaml
MacOSAppBundle:
  AppTransportSecuritySettings:
    AllowsLocalNetworking: true
    ExceptionDomains:
      example.org:
        NSExceptionAllowsInsecureHTTPLoads: true
```

### 4.2 Signing, notarisation and the App Store

What Apple requires of a macOS application, and the keys with which sd-cli bundle meets it, `Distribution`, `Capabilities`, `PrivacyManifest`, `Signature`, `Notarization`, `DiskImage` and `InstallerPackage`, with the check of the bundle before it's signed, are in the annex to this manual, [BundlerManual-AppleCompliance.md](BundlerManual-AppleCompliance.md).

### 4.3 Traits

`Traits` and `DefaultTraits` choose the traits of the package that the product is built with, which can enable traits of its dependencies in turn, such as SwiftDuet's:

```yaml
Traits: [HotReloadable]     # the default traits, and HotReloadable
DefaultTraits: false        # without the default traits: only those of Traits
Traits: all                 # every trait of the package
```

SwiftPM's own `--traits` replaces the default traits unless its list names `defaults`; sd-cli bundle names them for you while `DefaultTraits` is `true`, so `Traits: [HotReloadable]` builds with `--traits defaults,HotReloadable`. `Traits: all` with `DefaultTraits: false` is an error. sd-cli bundle reads the dependencies with the same traits, so the licences it copies follow them: those of swift-log, on Windows and Linux, go only with SwiftDuet's `WithAppleSwiftLog` trait.

### 4.4 `LinuxElfFolder`

| Key | Default | Meaning |
|---|---|---|
| `ExecutableName` | the product's name | The executable's name in the folder. It's also what the desktop matches the windows with, `StartupWMClass`, except in a Flatpak, where that's the `AppID`. |
| `Packaging` | `copy` | How the folder carries Swift's own libraries, and whether it's packed into one executable: `system`, `copy`, `static` or `wrappe` (section 4.6). |
| `WrappeCompressionLevel` | `22` | The level of Zstandard's compression with which wrappe packs the folder, with `Packaging: wrappe`: from `0`, the fastest, to `22`, the smallest (section 4.6). |
| `Categories` | | A list of the categories of the desktop's menu, such as `[Utility]` or `[Development, IDE]`, from freedesktop.org's menu specification. |
| `DesktopEntry` | | A dictionary of keys for the `.desktop` file, which go over those sd-cli bundle writes. A value is a string, a number, a Boolean or a list of them, which becomes a list separated by `;`. A key may have a locale, as in `Comment[pt]`. |
| `FreeDesktopIcon` | | The application's icon in hicolor: an `.svg` file, or a dictionary with `SVGIcon`, `PNGIcons` or both (section 6). `SVGIcon` is an SVG, the scalable icon, installed as `icons/hicolor/scalable/apps/<AppID>.svg`. `PNGIcons` is a dictionary of PNGs drawn for particular sizes, from size in pixels to file, such as `{16: Icons/App-16.png}`, each installed as it is, instead of the image of that size made from `Icon`. |
| `SVGIcon`, `PNGIcons` | | Deprecated: the same keys outside `FreeDesktopIcon`. They still work, with a warning, and are ignored when there's a `FreeDesktopIcon`. |
| `TapeArchive` | not archived | A tar into which the folder is packed, compressed if you ask, which the output directory holds instead of it (section 4.7). |
| `Flatpak` | no Flatpak | A Flatpak's manifest, with the files that it installs, which the output directory holds instead of the folder, and the Flatpak itself in a single file, if you ask ([BundlerManual-Flatpak.md](BundlerManual-Flatpak.md)). |

sd-cli bundle writes these keys in the `[Desktop Entry]` group of `<AppID>.desktop`: `Type` (`Application`), `Name`, `Exec` (the executable's name, followed by `%U` when the profile has `URLSchemes` or `DocumentTypes`), `Icon` (the `AppID`, when the profile has `Icon` or `FreeDesktopIcon`), `Terminal` (`false`), `Categories`, `StartupWMClass` (the executable's name or, with `Flatpak`, the `AppID`), `X-AppVersion` (the whole version) and `MimeType` (`x-scheme-handler/<scheme>` for each of `URLSchemes`, and the `MIMEType` of each of `DocumentTypes`). `DesktopEntry` adds keys and replaces any of them, except that the handlers and the MIME types are added to its `MimeType`, after its own types:

```yaml
LinuxElfFolder:
  Categories: [Utility]
  DesktopEntry:
    Comment: Makes UUIDs
    Comment[pt]: Gera UUIDs
    Exec: UUIDBar %F                     # opens the files the file manager gives it
    MimeType: [text/plain]
```

The values are written with the escapes of the file's strings, such as `\n` for a new line.

The executable finds the libraries beside it through the run-path `$ORIGIN`, which sd-cli bundle adds when linking, because SwiftPM doesn't always. The libraries are those `ldd` lists for it, which includes those they load in turn: the build's own, such as the products of type `.dynamic` of the packages it depends on, always; and the toolchain's, from its `lib/swift/linux`, with `Packaging: copy` or `wrappe`. GTK, WebKitGTK and the C library come with the system. The executable keeps the run-path of the toolchain's libraries too, which the compiler adds: it doesn't exist on other machines.

The folder runs from anywhere without being installed, whatever its name except `Linux`, exactly: Foundation takes the executable in it for one inside a bundle and looks for the resources two directories above, so an application with resources stops as it starts. sd-cli bundle warns of an output directory, or a `RootDirectory` of `TapeArchive`, with that name; a folder packed with `Packaging: wrappe` isn't affected. Without its `.desktop` file, the desktop doesn't know its name or its icon.

### 4.5 `WindowsExeFolder`

| Key | Default | Meaning |
|---|---|---|
| `Ico` | | An `.ico` file. It wins over `Icon`. |
| `ExecutableName` | the product's name | The executable's name in the folder, with or without `.exe`. |
| `Architectures` | the PC's | A list with `x86_64`, `arm64` or both. With both, sd-cli bundle makes a folder, or a zip, for each. |
| `Packaging` | `copy` | How the folder carries Swift's own DLLs, and whether it's packed into one executable: `system`, `copy`, `static` or `wrappe` (section 4.6). |
| `WrappeCompressionLevel` | `22` | The level of Zstandard's compression with which wrappe packs the folder, with `Packaging: wrappe`: from `0`, the fastest, to `22`, the smallest (section 4.6). |
| `AddVisualC++Runtime` | `false` | Whether the folder carries the Visual C++ runtime's DLLs that the binaries import, such as `vcruntime140.dll` and `msvcp140.dll`, so that the application runs without Microsoft's Visual C++ Redistributable. No effect with `Packaging: system`. |
| `Console` | `false` | Whether the executable opens a console window, as a console program does. |
| `DPIAwareness` | `PerMonitorV2` | How the executable handles the screens' scales, as its manifest declares it: `Unaware`, `System`, `PerMonitor` or `PerMonitorV2`. |
| `CompanyName` | | The executable's `CompanyName`. |
| `FileDescription` | the profile's `Name` | The executable's `FileDescription`, which the taskbar and the Task Manager show as the application's name. |
| `Signature` | not signed | The certificate that signs the executable and the DLLs, with `signtool`, and the timestamp ([BundlerManual-MicrosoftCompliance.md](BundlerManual-MicrosoftCompliance.md), section 1). |
| `MSIX` | no package | An MSIX package, for the Microsoft Store or to install from anywhere else, which the output directory holds instead of the folder ([BundlerManual-MicrosoftCompliance.md](BundlerManual-MicrosoftCompliance.md), section 2). |
| `ZipArchive` | not archived | A zip into which the folder is packed, which the output directory holds instead of it (section 4.7). |

The executable that SwiftPM links gets its identity after the build, because `swift build`'s options reach every binary it links, the build's DLLs among them. sd-cli bundle writes a resource script with the icon, the version information and the manifest, compiles it with the Windows SDK's `rc`, and puts the resources into the executable with Windows's `UpdateResourceW`; then, unless `Console` is `true`, it gives the executable the graphical subsystem, so that Windows starts it without a console window. The version information has:

- `FILEVERSION` and `PRODUCTVERSION`: the version's `X.Y.Z` and `BuildNumber`, or 0, four numbers of 65535 or less;
- `ProductVersion`: the whole version, such as `1.2.0-beta.1`; `FileVersion`: the four numbers;
- `ProductName`: `Name`; `FileDescription`; `CompanyName`; `LegalCopyright`: `Copyright`; `InternalName` and `OriginalFilename`: the executable's name.

The manifest declares `DPIAwareness`, Windows 10 and 11 as the systems the application is made for, version 6 of the common controls, whose look the system's message boxes take, and the rights of the user who runs it, `asInvoker`, so that Windows never asks for an administrator's.

```yaml
WindowsExeFolder:
  CompanyName: Example Ltd
  FileDescription: Example Editor
```

The executable finds the DLLs beside it, the first directory Windows searches. The DLLs are those it imports, and those they import in turn, from the toolchain's `llvm-objdump -p`: the build's own, such as the products of type `.dynamic` of the packages it depends on, always; and the toolchain's, from its `runtimeLibraryPaths`, unless `Packaging` is `system`. The Visual C++ runtime's, such as `vcruntime140.dll` and `msvcp140.dll`, which Swift's DLLs import, and the binaries too with `static`, are Microsoft's: by default the folder doesn't carry them, the system must have them from Microsoft's Visual C++ Redistributable, and sd-cli bundle names those it left out. With `AddVisualC++Runtime: true`, and a `Packaging` other than `system`, they're copied too, found by name in the build's directory, the toolchain's or the system's, wherever they are first; one that isn't found gets a warning. Microsoft's terms for redistributing them, those of Visual Studio's licence, are then the application's to follow. WebView2's loader is linked into the executable, and the WebView2 Runtime comes with Windows 11.

Windows has no executable for two architectures, so with both in `Architectures` sd-cli bundle builds the product twice, and the output directory has a directory for each, or a zip for each, named with the architecture before the extension:

```yaml
WindowsExeFolder:
  Architectures: [x86_64, arm64]
```

```text
Distributables/
    x86_64/                        with UUIDBar.exe and the rest of the folder
    arm64/
```

With `ZipArchive`'s `FileName: UUIDBar.zip`, they are `UUIDBar-x86_64.zip` and `UUIDBar-arm64.zip`, and with `MSIX`, a single `.msixbundle` holds both. The debug symbols of `DebugSymbols: separate` always go in the directory of their architecture.

Of the two architectures, one isn't the PC's, and it needs more of the PC:

- Visual Studio's MSVC build tools for it, which Swift links with, and whose Visual C++ runtime `AddVisualC++Runtime: true` copies, because the system's is for the PC's architecture;
- with `Packaging: copy`, Swift's redistributable for it, a merge module that Swift's installer puts in `Redistributables`, from which sd-cli bundle takes Swift's DLLs, since the toolchain has only the PC's;
- a `Packaging` other than `wrappe`, whose runner is for the PC's architecture.

sd-cli bundle checks for the last two, and for the Visual C++ runtime, before building. SwiftPM's default build system can't build for another architecture on Windows yet, so that build uses the older one, `--build-system native`, about which SwiftPM warns that it's deprecated. Afterwards, sd-cli bundle checks that the executable and each DLL are for the architecture asked for.

### 4.6 `Packaging`

`Packaging`, in `WindowsExeFolder` and `LinuxElfFolder`, says how the folder carries Swift's own libraries, which Windows and Linux don't have, and whether it's packed into one executable. An application bundle has no `Packaging`: macOS has Swift's libraries, which a bundle never carries.

| Value | Swift's runtime | What the output directory has |
|---|---|---|
| `system` | Loaded from the system, which must have it where Windows or the dynamic linker finds it. | The executable, the build's libraries, the resource bundles and `Licenses`; on Linux, the `.desktop` file and the icons too. |
| `copy`, the default | Swift's DLLs or shared libraries, which the executable and the build's libraries share, copied beside them. | What `system` has, and Swift's libraries. |
| `static` | Linked into the executable and into each dynamic library of the build, with `swift build --static-swift-stdlib`. | What `system` has. On Windows, the binaries still import the Visual C++ runtime's DLLs, which the system must have, or which `AddVisualC++Runtime` copies. |
| `wrappe` | As with `copy`. | One executable, packed with wrappe, and `Licenses`; on Linux, the `.desktop` file and the icons too. The folder of `copy`, resource bundles included, is inside it. |

With `static`, each binary has a copy of Swift's runtime of its own, so a package whose dynamic libraries exchange Swift's types with the executable is better with `copy` or `wrappe`. On Windows, a debug build can't link Swift's runtime statically, because Swift's static Foundation clashes with `SwiftOnoneSupport`, which only debug builds link: with `Configuration: debug`, sd-cli bundle warns, and packs the folder as `wrappe` does.

With `wrappe`, sd-cli bundle makes the folder as `copy` does, in a temporary directory, and packs it into one executable with [wrappe](https://github.com/Systemcluster/wrappe), named as the executable is, with Zstandard's compression at the level of `WrappeCompressionLevel`, the highest unless the profile says otherwise. The first time it runs, and after each new build, it unpacks the folder into the user's local application data, `%LOCALAPPDATA%\<AppID>\<version>` on Windows and `~/.local/share/<AppID>/<version>` on Linux, where `<version>` is the version, `BuildNumber` and the first 8 hexadecimal digits of the folder's SHA-256 digest, such as `1.0.0-5-0abc01ff`, and runs the executable there, with the current directory it was given; `Bundle.module` finds the resource bundles beside it. On Windows, wrappe's runner keeps the executable's icon, version information, manifest and subsystem. wrappe's licences, in `Wrappe.txt`, go with the application. Old versions stay in the application's directory until they're removed.

### 4.7 `ZipArchive` and `TapeArchive`

An archive packs the distributable into one file, which is all that the output directory then gets: no `.app`, and none of the folder's executable, libraries, resource bundles, `Licenses` or, on Linux, `.desktop` file and icons. sd-cli bundle makes the distributable in a temporary directory, as it would without the archive, and packs only what it made there, so the archive never has the output directory's other files, such as the `.gitignore` that keeps it empty in git, or what an earlier distributable left; those stay where they are. On macOS, the bundle is signed, notarised and stapled before it's zipped; with a `DiskImage` or an `InstallerPackage`, the zip holds the disk image or the package instead of the bundle, as the annex [BundlerManual-AppleCompliance.md](BundlerManual-AppleCompliance.md) explains. On Windows, an `MSIX` goes without a `ZipArchive`, because a package is compressed already.

| Format | Key | Made with | Default level |
|---|---|---|---|
| `MacOSAppBundle` | `ZipArchive` | `ditto` | `9` |
| `WindowsExeFolder` | `ZipArchive` | PowerShell 7's `Compress-Archive` | `Optimal` |
| `LinuxElfFolder` | `TapeArchive` | GNU tar, and `xz` or `gzip` with `Compress` | `9` |

| Key | Formats | Default | Meaning |
|---|---|---|---|
| `FileName` | all | required | The archive's name in the output directory, with its extension, such as `MyApp.zip` or `MyApp.tar.xz`. |
| `Level` | `ZipArchive` | `9` on macOS, `Optimal` on Windows | On macOS, zlib's level, from `0`, no compression, to `9`, the smallest. On Windows, one of `Compress-Archive`'s, which takes no numbers: `Optimal`, the smallest, `Fastest` or `NoCompression`. |
| `RootDirectory` | `WindowsExeFolder`, `LinuxElfFolder` | the archive's root | A directory inside the archive that holds the folder's files, such as `MyApp-1.0.0`. A bundle is a directory itself, always at the root, so a macOS `ZipArchive` has no `RootDirectory`. |
| `Compress` | `TapeArchive` | uncompressed | How the tar is compressed: `Compressor`, which it needs, `xz` or `gz`, and `Level`, from `0` to `9` with `xz` and from `1` to `9` with `gz`, `9` by default. |

```yaml
"Mac: Base":
  MacOSAppBundle:
    ZipArchive:
      FileName: UUIDBar.zip

"Windows: Base":
  WindowsExeFolder:
    ZipArchive:
      FileName: UUIDBar.zip
      RootDirectory: UUIDBar

"Linux: Base":
  LinuxElfFolder:
    TapeArchive:
      FileName: UUIDBar-#GitTag.tar.xz       # UUIDBar-3.5.2.tar.xz, with git's macros (section 5)
      RootDirectory: UUIDBar-#GitTag
      Compress:
        Compressor: xz
```

`FileName` is taken as it is, so it gives the extension: one other than the archive's usual ones, `.zip`, `.tar`, `.tar.xz` or `.txz` with `xz`, and `.tar.gz` or `.tgz` with `gz`, gets a warning. It and `RootDirectory` are files' names, without `/`, and on Windows without `\ : * ? " < > |` either. The archive replaces one of the same name only with `--force`.

On macOS, `ditto` zips the bundle without resource forks, extended attributes, ACLs or quarantine, `--norsrc --noextattr --noacl --noqtn`: macOS gives every file sd-cli bundle writes the attribute `com.apple.provenance`, which the Finder's way of zipping, `--sequesterRsrc`, would keep in a `__MACOSX` directory of `._` files. A bundle needs none of them, because its signature and its stapled ticket are files.

On Windows, the zip is made with PowerShell 7, `pwsh`, and not with the Windows PowerShell 5.1 that comes with Windows, whose `Compress-Archive` writes the paths in the archive with `\`, which the tools of other systems don't take for directories.

On Linux, the tar's files are owned by root, user and group 0, without the names of who made it, and keep their permissions, such as the executable's. `xz` or `gzip` then compresses it, and `gzip` keeps neither the tar's name nor its time inside.

### 4.8 Compiler and linker options

Cross-platform compiler and linker keys sit at the top level of a profile, beside `Configuration` and `Traits`. Platform-specific build keys live in `MacOSBuilding`, `LinuxBuilding` and `WindowsBuilding` rather than inside `MacOSAppBundle`, `LinuxElfFolder` or `WindowsExeFolder`, so they stay independent of the packaging format and can be declared once in a shared `Base` profile:

```yaml
Base:
  Optimization: size
  Defines: [PRODUCTION]
  DebugSymbols: separate
  MacOSBuilding:
    LinkerFlags: [-no_compact_unwind]
  LinuxBuilding:
    Linker: lld
  WindowsBuilding:
    StackSize: 8388608
```

In `release` builds, sd-cli bundle enables safe zero-extra-tool defaults automatically: `DeadStrip: true`, `ScrubBuildPaths: true`, `LinuxBuilding.AsNeeded: true`, `LinuxBuilding.Hardening: true` and `WindowsBuilding.Hardening: true`. In `debug` builds, all five default to `false`.

- **`Optimization`** (`none`, `speed`, `size`, `unchecked`): passes `-Onone`/`-O0`, `-O`/`-O2`, `-Osize`/`-Os` or `-Ounchecked`/`-O3` to Swift, C and C++. `unchecked` warns that Swift's runtime safety checks are removed; mismatches with `Configuration` also warn.
- **`DeadStrip`**: passes `--enable-dead-strip` or `--disable-dead-strip` (plus `/OPT:REF` on Windows). If the product uses `Cassette`, sd-cli bundle checks any `*.cassette.c` files in its target closure and warns if one was generated without `__attribute__((constructor, used))`, advising you to regenerate it with `sd-cli cassette`.
- **`CrossModuleOptimization`**: passes `-Xswiftc -cross-module-optimization`. Warns when used with an unoptimised build.
- **`LTO`** (`none`, `thin`, `full`): passes `--experimental-lto-mode=thin` or `full`. Warns in `debug` builds, and checks cassette C files for `used`. Note that Swift 6.4's default `swiftbuild` engine has a known issue with `--experimental-lto-mode`; single-architecture builds can opt into `--build-system native` via `SwiftBuildFlags` if needed.
- **`Defines`**: each entry must be a valid ASCII compilation identifier (`[A-Za-z_][A-Za-z0-9_]*`, without `-D` or `=VALUE`) and is passed with `-D` to Swift, C and C++.
- **`DebugSymbols`** (`embedded`, `separate`, `none`):
  - `separate`: builds with debug info, writes separate symbol files beside the distributable in the output directory (`.dSYM` on macOS via `dsymutil`, `.debug` on Linux via `objcopy`, `.pdb` on Windows) without placing them inside bundles, archives or `wrappe` executables, and strips shipped binaries on macOS (`strip -x`, before signing) and Linux (`strip --strip-unneeded`).
  - `none`: passes `-debug-info-format none` and strips shipped binaries on macOS and Linux.
  - `embedded`: keeps debug info in the binaries (on Windows, warns that debug symbols are written to a `.pdb` file).
- **`ScrubBuildPaths`**: remaps the package's source directories (`-file-prefix-map` / `-ffile-prefix-map` / `-fmacro-prefix-map`, plus `/PDBALTPATH:%_PDB%` on Windows) so local machine paths aren't embedded in compiled binaries, without rewriting `.bundlerBuild` caches that `dsymutil` needs.
- **`Sanitizers`** (`address`, `thread`, `undefined`): passes `--sanitize`. `address` and `thread` can't be combined; `thread` is rejected on Windows; any sanitiser is rejected for macOS `DeveloperID` and `AppStore` distributions and warns on `release` builds.
- **`SwiftFlags`, `CFlags`, `CxxFlags`, `LinkerFlags`**: available both at the profile level and inside `MacOSBuilding`, `LinuxBuilding` and `WindowsBuilding` (where the platform's lists are appended after the profile's). sd-cli bundle adds `-Xswiftc`, `-Xcc`, `-Xcxx` and `-Xlinker` automatically and rejects repeating those wrappers. It also warns on flags that look combined into one string, on `-target` on macOS, on `-no-toolchain-stdlib-rpath` on Linux, and on `/SUBSYSTEM` or `/ENTRY` on Windows.

Platform-specific building blocks:

| Block | Key | Default | Meaning |
|---|---|---|---|
| `MacOSBuilding` | `SwiftFlags`, `CFlags`, `CxxFlags`, `LinkerFlags` | | macOS-specific pass-through flags appended after the profile's. |
| `LinuxBuilding` | `Linker` | `default` | Linker driver: `default`, `lld`, `mold` or `gold` (checked on `PATH` before building). |
| `LinuxBuilding` | `AsNeeded` | `true` in `release`, `false` in `debug` | Passes `-Xlinker --as-needed` so unused shared libraries aren't recorded as dependencies. |
| `LinuxBuilding` | `Hardening` | `true` in `release`, `false` in `debug` | Passes `-z relro`, `-z now` and `-z noexecstack`. |
| `LinuxBuilding` | `SwiftFlags`, `CFlags`, `CxxFlags`, `LinkerFlags` | | Linux-specific pass-through flags appended after the profile's. |
| `WindowsBuilding` | `ICF` | `false` | Enables identical COMDAT folding (`/OPT:ICF`); requires `DeadStrip` not to be `false`. |
| `WindowsBuilding` | `Hardening` | `true` in `release`, `false` in `debug` | Passes `/DYNAMICBASE`, `/NXCOMPAT` and `/HIGHENTROPYVA`. |
| `WindowsBuilding` | `StackSize` | | Reserved stack size in bytes (`/STACK:<bytes>`), at least 65,536 (64 KiB); warns if not a multiple of 4096. |
| `WindowsBuilding` | `SwiftFlags`, `CFlags`, `CxxFlags`, `LinkerFlags` | | Windows-specific pass-through flags appended after the profile's. |

## 5. The version and the macros

`Version` must start with three numbers separated by full stops, `X.Y.Z`; anything can follow, such as `-beta.1`. The fields of the system that take only numbers, such as `CFBundleShortVersionString`, get the `X.Y.Z`, and the others the whole version.

Two macros read from git, in the package's directory, and one from the environment, wherever they appear in any string of the profile: `Version`, and every other, such as `Name`, `Copyright`, an archive's `FileName`, the values of `InfoPlist` and `DesktopEntry`, at any depth, and the elements of lists, such as `SwiftBuildFlags`. Keys, such as those of `InfoPlist`, keep them as they are.

| Macro | Replaced by |
|---|---|
| `#GitTag` | The latest tag reachable from the current commit, from `git describe --tags --abbrev=0`, without the `v` before its first number: `v3.5.2` gives `3.5.2`, and `release-3` stays as it is. In `Version`, the result must start with `X.Y.Z`. |
| `#GitCommit` | The short hash of the current commit, 12 characters, from `git rev-parse --short=12 HEAD`. |
| `($VAR)` | The value of the environment variable `VAR`, whose name has ASCII letters, digits and `_`, and doesn't start with a digit. It's an error if the variable isn't set; if it's empty, so is what replaces the macro. `$VAR`, `${VAR}` and `$(VAR)` aren't macros, and stay as they are. |

```yaml
Version: "#GitTag-#GitCommit"         # 3.5.2-d5487fbb2c65
MacOSAppBundle:
  ZipArchive:
    FileName: UUIDBar-#GitTag-($CHANNEL).zip     # UUIDBar-3.5.2-beta.zip, with CHANNEL=beta
```

A value that starts with a macro of git's, or has one after a space, needs quotes, because there YAML's `#` starts a comment: `"#GitTag-#GitCommit"` and `"Built from #GitCommit"` need them, and `UUIDBar-#GitTag.zip` doesn't. `($VAR)` needs none. The macros are replaced after inheritance and before the values are checked, so a value that the tag makes wrong, such as a `FileName` with the `/` of `release/3`, is an error. What replaces a macro isn't searched for macros again. git is asked about each of its macros once, and is needed only when a string of the profile has one.

Only the variables of the chosen profile and its parents need to be set, for `sd-cli bundle mailbox` too. sd-cli bundle hides only the value of `Password` (see [BundlerManual-MicrosoftCompliance.md](BundlerManual-MicrosoftCompliance.md)) in its messages, so don't put a secret in another key.

## 6. The icon

`Icon`, a PNG of 1024 by 1024 pixels, is the icon of every format, converted by each with the system's tools. A format's own keys win over it:

| Format | Its own keys | From `Icon` |
|---|---|---|
| `MacOSAppBundle` | `AppIcon` (an Icon Composer file), `Icns` | `sips` makes the sizes of an icon set, and `iconutil` the `.icns` |
| `WindowsExeFolder` | `Ico` | ImageMagick 7's `magick` makes an `.ico` with the sizes 256, 128, 64, 48, 32 and 16, the executable's icon |
| `LinuxElfFolder` | `FreeDesktopIcon` | ImageMagick 7's `magick` makes hicolor's sizes 16, 24, 32, 48, 64, 128, 256 and 512, in `icons/hicolor/<N>x<N>/apps/<AppID>.png`, except those `PNGIcons` gives |

Icon Composer's icons, with their layers and Liquid Glass, need Xcode's `actool`, which comes with Xcode and not with the Command Line Tools.

On Linux, a small icon often has to be drawn differently, with fewer details, rather than scaled down. In `FreeDesktopIcon`, `PNGIcons` gives those sizes as they were drawn, and `SVGIcon` the scalable icon, which the desktop scales to the sizes it has no PNG for:

```yaml
LinuxElfFolder:
  FreeDesktopIcon:
    SVGIcon: Artwork/Icon/Icon.svg
    PNGIcons:
      16: Artwork/Icon/Icon-16.png
      24: Artwork/Icon/Icon-24.png
      32: Artwork/Icon/Icon-32.png
```

With only the SVG, its path is enough: `FreeDesktopIcon: Artwork/Icon/Icon.svg`.

A size of `PNGIcons` is one of those hicolor has directories for: 16, 22, 24, 32, 36, 48, 64, 72, 96, 128, 192, 256 or 512. sd-cli bundle checks, before building, that each file is a PNG of that width and height. With `Icon`, it still makes the standard sizes that `PNGIcons` doesn't give; when `PNGIcons` gives them all, it doesn't need `Icon` or `magick`.

The documents of each of `DocumentTypes` have an icon of their own. The type's `Icon`, a PNG of 1024 by 1024 pixels, serves every platform, converted as the application's is, and a platform's own key replaces it there:

```yaml
DocumentTypes:
  - Name: Vending Machine Document
    # …
    Icon: Artwork/Document/Document.png
    MacOSIcon:
      Background: Artwork/Document/Background.png
      Image: Artwork/Document/Image.png
      Text: Vending
    WindowsIcon: Artwork/Document/Document.ico
    FreeDesktopIcon:
      SVGIcon: Artwork/Document/Document.svg
      PNGIcons:
        16: Artwork/Document/Document-16.png
```

| Key | What it takes | Without it and without `Icon` |
|---|---|---|
| `MacOSIcon` | One of three: a dictionary of layers that macOS draws on a page of its own; an `.icns` file; or `auto`, the icon that macOS makes by itself, which a type with `Icon` for the other platforms can keep | The same as `auto`: a page with the application's icon and the extension |
| `WindowsIcon` | An `.ico` file | Windows's generic icon |
| `FreeDesktopIcon` | An `.svg` file, or a dictionary with `SVGIcon`, `PNGIcons` or both, which are as those of the `FreeDesktopIcon` of `LinuxElfFolder`, except that no size is made from `Icon` | The theme's generic icon |

The systems show a PNG, an `.icns`, an `.ico` or an SVG as it is, so draw the page in it, on a transparent background. The layers of `MacOSIcon`, of which there must be at least one, are:

- `Background`, a square PNG of 1024 by 1024 pixels, which macOS cuts to the shape of the page, with its folded corner.
- `Image`, a square PNG of 512 by 512 pixels, for the middle of the page.
- `Text`, for the bottom of the page, which macOS writes in capitals.

macOS draws only the layers it's given, except that `Text` alone goes under the application's icon. Layers are part of the type's declaration, so a type with `Declaration: System` can't have them, and `Background` and `Image` need `actool`, as `AppIcon` does.

- On macOS, the whole icons are `Contents/Resources/Document-<extension>.icns`, with the type's first extension, and the layers' images are in `Assets.car`.
- On Windows, the icons are in the executable, whose resources number them from 101, in the order of the types, and the application registers them with the types.
- On Linux, they're `icons/hicolor/<N>x<N>/mimetypes/<type>.png` and `icons/hicolor/scalable/mimetypes/<type>.svg`, where `<type>` is the MIME type with `-` instead of `/`. There, an icon belongs to the type, whatever opens the documents, so a type with `Declaration: System` keeps the theme's, and `Icon` isn't installed for it; `FreeDesktopIcon` is, for the themes that have none.

## 7. Licences

An application that uses SwiftDuet distributes code that isn't its own, whose licences require their text to travel with it: the files of SwiftDuet's `Licenses` directory, which its [README](../Licenses/README.md) describes. sd-cli bundle copies those the application needs, from the SwiftDuet it was built with, into the distributable: on macOS, into `Contents/Resources/Licenses`, and on Windows and Linux into the folder's `Licenses`.

- `SwiftDuet.txt`, always.
- `WebView2.txt`, on Windows.
- `LZ4.txt`, if the product depends on the `Cassette` or the `CassettePacking` product.
- `Yams.txt`, `LibYAML.txt` and `PathWorks.txt`, if the product depends on the `SwiftDuetBundler` product.
- `SwiftLog.txt` and `SwiftLogNotice.txt`, on Windows and Linux, if SwiftDuet has its `WithAppleSwiftLog` trait, which the application enables in its `Package.swift` or in `Traits`.
- `Wrappe.txt`, on Windows and Linux with `Packaging: wrappe`.

`Licenses` chooses which licences go in, with these keys:

| Key | Default | Meaning |
|---|---|---|
| `SwiftDuetLicenses` | `true` | Whether the licences of what SwiftDuet brings, the files above, go with the application. |
| `Copy` | | A list of files and directories to copy into the same directory, relative to the configuration file's directory: a file is copied under its own name, and a directory's contents, subdirectories included, go directly into it, without the directory's name. |

```yaml
Base:
  Licenses:
    Copy:
      - ThirdParty/Licenses        # LICENSE-Foo.txt, … go into Licenses/
      - Artwork/LICENSE.txt        # goes into Licenses/LICENSE.txt
```

`Copy` is for the licences of your own dependencies, which `SwiftDuetLicenses` doesn't cover. Every path must exist, and two files that would be written to the same place, whatever the case of their letters, or one of them and a licence of SwiftDuet, are an error that names both, checked before building. As with any list, a profile's `Copy` replaces its parents' whole.

`Licenses: true` and `Licenses: false` are `SwiftDuetLicenses: true` and `SwiftDuetLicenses: false`. Set it to `false` to show SwiftDuet's licences some other way, such as in an About window, and copy them yourself.

## 8. The identity in the application's code

The profile's identity can reach the application's code as Swift, through a convention: a target of the package named `SDBundlerMailbox`, `SDBundleMailbox` or `SDMailbox`. If the package has more than one, sd-cli bundle takes the first in that order and leaves the others. Before building, sd-cli bundle writes `AppIdentity.swift` in that target's directory, or creates it, with the values of the profile:

```swift
// swiftformat:disable fileHeader

// This file is generated by sd-cli bundle. Don't change or delete it: sd-cli bundle writes it again every time it makes a
// distributable, so changes to it are lost, and what imports SDBundlerMailbox needs it to compile.

/// The application's identity, as the profile Mac of the configuration file gives it.
///
/// sd-cli bundle writes this file every time it makes a distributable, so changes to it are lost: change the profile
/// instead.
public struct AppIdentity: Sendable {
    public static let appID = "org.swiftduet.uuidbar"
    public static let name = "UUIDBar"
    public static let version = "1.0.0"
    public static let numericVersion = "1.0.0"
    public static let buildNumber: Int? = nil
    public static let copyright: String? = "© 2026 Rui Nelson Carneiro"
    public static let urlSchemes: [String] = []
    public static let documentTypes: [(name: String, extensions: [String], mimeType: String?, iconID: UInt16?)] = []
    public static let profile = "Mac"
}
```

Declare the target and make the executable depend on it:

```swift
targets: [
    .target(name: "SDBundlerMailbox"),
    .executableTarget(name: "UUIDBar", dependencies: ["SDBundlerMailbox", …]),
]
```

```swift
import SDBundlerMailbox

let title = "\(AppIdentity.name) \(AppIdentity.version)"
```

An application that opens URLs of its own schemes, opens documents, or runs as a single instance, gives SwiftDuet its identifier, schemes and document types from it, before `Desktop.shared.run()`:

```swift
Desktop.shared.applicationID = AppIdentity.appID
Desktop.shared.urlSchemes = AppIdentity.urlSchemes
Desktop.shared.documentTypes = AppIdentity.documentTypes.map(DocumentType.init)
```

Its header says that sd-cli bundle generated it and that it shouldn't be changed or deleted, after a directive that stops swiftformat's `fileHeader` rule, which `--header strip` would apply, from removing that comment. The file stays as sd-cli bundle wrote it, and is committed with the package, so that you and the compiler see what the application gets, and the everyday build, which sd-cli bundle doesn't touch, compiles. It's rewritten only when its text changes, so it changes in the repository only when the identity does; a value with `#GitCommit`, such as the version, changes it with every commit. The values are the same on every platform, inside the executable, with no file beside it. If the product doesn't depend on the target, sd-cli bundle warns that `AppIdentity` doesn't reach it. A package without the target gets nothing.

`sd-cli bundle mailbox` writes the file, in the same way, without building or making a distributable (section 9.1), such as after a change to the profile, so that the everyday build sees it. The profile can be of any platform. A package without the target is then an error.

## 9. Running it

### 9.1 The command line

```text
sd-cli bundle [Package.swift] [Distribute.yaml...] -p <profile> -o <directory> [-f|--force] [-c|--clean] [--color auto|always|never] [-q|--quiet] [--json]
```

| Option | Meaning |
|---|---|
| `Package.swift`, `Distribute.yaml` | The package's manifest and one or more configuration files, in any order, told apart by their extensions (`.swift`, and `.yaml` or `.yml`); the configuration files apply in the order they're given (section 3.4). The defaults are `Package.swift` and `Distribute.yaml` in the current directory. |
| `-p`, `--profile` | The profile to make. |
| `-o`, `--output` | The directory the distributable goes into, created if needed: `Distributables/UUIDBar.app` on macOS. On Windows and Linux, the folder is the directory itself: sd-cli bundle writes its files there, and leaves the others. With an archive, the directory gets only the archive (section 4.7). |
| `-f`, `--force` | Replaces the distributable if it's already there; without it, that's an error, checked before building. On Windows, a distributable is there when the output directory has its `<ExecutableName>.exe`, and on Linux its `<AppID>.desktop`, or a Flatpak's `<AppID>.yml`; its files are replaced, and those that the new one doesn't make, such as Swift's libraries after a change to `Packaging: static`, stay. With an archive, it's there when the output directory has a file of its `FileName`. |
| `-c`, `--clean` | Removes `.bundlerBuild` once the distributable is made, to free the disk it takes. A build that fails leaves it. The next run starts from nothing (section 9.3). |
| `--apple-compliance-check` | `true` or `false`, `true` by default: whether to check a macOS bundle against Apple's rules before signing it ([BundlerManual-AppleCompliance.md](BundlerManual-AppleCompliance.md), section 9). No effect on Windows and Linux. |
| `--color` | `auto` (the default), `always` or `never`: controls ANSI colours. In `auto` mode, colours are enabled on terminals unless `NO_COLOR`, `CLICOLOR=0` or `TERM=dumb` is set, and forced by `CLICOLOR_FORCE`. |
| `-q`, `--quiet` | Suppresses progress messages and external build-tool output, keeping warnings and errors. |
| `--json` | Suppresses human output and writes a single machine-readable JSON result (`ok`, `outputs`, `warnings`, `progress`, `error`) to standard output. |
| `-h`, `--help` | Shows the options. |

It exits with status 0 when it has made the distributable, and 1 at the first error.

```text
sd-cli bundle mailbox [Package.swift] [Distribute.yaml...] -p <profile>
```

Writes only `AppIdentity.swift` into the package's mailbox target, `SDBundlerMailbox`, `SDBundleMailbox` or `SDMailbox`, with the values of the profile, as section 8 says, and builds nothing. `Package.swift`, `Distribute.yaml` and `-p` are as above, but the profile can be of any platform. It exits with status 0 when the file is as the profile says, and 1 at the first error, such as `the package has no SDBundlerMailbox, SDBundleMailbox or SDMailbox target`.

### 9.2 The command plugin

In a package that depends on SwiftDuet:

```text
swift package --allow-writing-to-package-directory sd-cli bundle [Distribute.yaml...] -p <profile> -o <directory> [-f] [-c]
```

`swift package --allow-writing-to-package-directory sd-cli bundle mailbox [Distribute.yaml...] -p <profile>` writes only the mailbox.

The options are those of the command line, and relative paths are relative to the package's directory. `--allow-writing-to-package-directory` gives the plugin the permission to write the distributable; on macOS, SwiftPM's sandbox lets it write only inside the package's directory, so the output directory must be there.

SwiftPM holds the lock of `.build` while a plugin runs, which doesn't stop sd-cli bundle, because it builds in `.bundlerBuild` (section 9.3). Inside the plugin's sandbox, which can't hold another, sd-cli bundle runs SwiftPM without its own.

### 9.3 Where it builds

sd-cli bundle builds in `.bundlerBuild`, at the root of the package, beside `.build`, never in `.build`. A build for a distributable has its own options, such as two architectures, which would make the build you make every day start again; apart, the two don't touch. The first build there starts from nothing, and takes as long as a first build does. Before it, sd-cli bundle copies the dependencies that `.build` already has, so that SwiftPM doesn't fetch them again, which the command plugin's sandbox wouldn't allow.

Add `.bundlerBuild` to the package's `.gitignore`, as `.build` is:

```text
/.bundlerBuild
```

## 10. The tools it needs

sd-cli bundle finds the tools on the `PATH`, and checks every one the profile needs before building. Those of signing, notarisation, disk images, installer packages and the compliance check on macOS are in the annex [BundlerManual-AppleCompliance.md](BundlerManual-AppleCompliance.md), section 10, and those of signing and of MSIX packages on Windows in the annex [BundlerManual-MicrosoftCompliance.md](BundlerManual-MicrosoftCompliance.md), section 3. Those of a Flatpak are in the annex [BundlerManual-Flatpak.md](BundlerManual-Flatpak.md), section 3.

| Tool | When | Where it comes from |
|---|---|---|
| `swift` | always | The Swift toolchain. |
| `otool` | `MacOSAppBundle`, to find the libraries the executable links | Xcode's Command Line Tools. |
| `ldd` | `LinuxElfFolder`, to find the libraries the executable loads | The GNU C Library, such as Debian's `libc-bin`. |
| `magick` | `LinuxElfFolder` with `Icon` and without all of its sizes in `PNGIcons`, `WindowsExeFolder` with `Icon` and without `Ico`, and either with a type of document that has `Icon` and not the platform's own key | ImageMagick 7, such as Debian's `imagemagick`, or on Windows `winget install ImageMagick.ImageMagick`. |
| `llvm-objdump` | `WindowsExeFolder`, to find the DLLs the executable imports | The Swift toolchain, beside `swift.exe`; sd-cli bundle takes that one, and not another on the `PATH`. |
| `rc` | `WindowsExeFolder`, to compile the executable's resources | The Windows SDK, which Swift needs: on the `PATH`, as in a Developer Command Prompt, or else the newest version under the registry's `KitsRoot10`. |
| `wrappe` | `Packaging: wrappe` | Rust's `cargo install wrappe`. |
| `sha256sum` | `LinuxElfFolder` with `Packaging: wrappe`, for the folder's digest | GNU coreutils, such as Debian's `coreutils`. |
| `git` | a string of the profile uses `#GitTag` or `#GitCommit` | Xcode's Command Line Tools, or git's own installer. |
| `sips`, `iconutil` | `MacOSAppBundle` with only `Icon`, or with a type of document that has only `Icon`; `sips` also for a `MacOSIcon` with `Background` or `Image` | macOS. |
| `actool` | `MacOSAppBundle` with `AppIcon`, or with a `MacOSIcon` with `Background` or `Image` | Xcode, found with `xcrun`. |
| `ditto` | `ZipArchive` of `MacOSAppBundle`, to zip the bundle | macOS. |
| `pwsh` | `ZipArchive` of `WindowsExeFolder` | PowerShell 7: `winget install Microsoft.PowerShell`. |
| `tar` | `TapeArchive` | GNU tar, such as Debian's `tar`. |
| `xz` | `TapeArchive` with `Compressor: xz` | XZ Utils, such as Debian's `xz-utils`. |
| `gzip` | `TapeArchive` with `Compressor: gz` | GNU gzip, such as Debian's `gzip`. |
| `dsymutil` | `MacOSAppBundle` with `DebugSymbols: separate` | Xcode's Command Line Tools. |
| `strip` | `MacOSAppBundle` or `LinuxElfFolder` with `DebugSymbols: separate` or `none` | Xcode's Command Line Tools on macOS; GNU binutils (`binutils`) on Linux. |
| `objcopy` | `LinuxElfFolder` with `DebugSymbols: separate` | GNU binutils (`binutils`). |
| `ld.lld`, `mold`, `ld.gold` | `LinuxBuilding.Linker: lld`, `mold` or `gold` | Your distribution's `lld`, `mold` or `binutils` package. |

## 11. Errors

Errors are printed to standard error as `sd-cli: error: <message>`, and warnings as `sd-cli: warning: <message>` (every line of multi-line messages starts with `sd-cli:`).

The errors of signing, notarisation, the provisioning profile, `Distribution`, `Capabilities`, `PrivacyManifest`, the disk image, the installer package and the compliance check are in the annex [BundlerManual-AppleCompliance.md](BundlerManual-AppleCompliance.md), section 11, and those of signing and of MSIX packages on Windows in the annex [BundlerManual-MicrosoftCompliance.md](BundlerManual-MicrosoftCompliance.md), section 4. Those of a Flatpak are in the annex [BundlerManual-Flatpak.md](BundlerManual-Flatpak.md), section 5.

| Error | What to do |
|---|---|
| `profile not selected or not found` | Give `-p` with a concrete profile of this platform; the message lists them. With `… is virtual, it has no format`, the profile only gives values to others. |
| `Distribute.yaml isn't valid YAML`, with `Put a profile key that names parents in quotes` | Write the key as `"Mac: Base":`. |
| `the profiles inherit in a cycle: A → B → A` | Remove one of the parents. |
| `the profile Mac inherits from Base, which doesn't exist` | Check the parent's name, which is case-sensitive. |
| `the profile Mac needs AppID, in itself or in a parent` | Add the key, usually to the virtual profile they share. |
| `the profile Mac has more than one format` | Make a profile for each format. |
| `… must be true or false`, `… must be a list of …` and the like | Give the value the type the tables of section 4 say. |
| `the profile Windows makes a WindowsExeFolder, which can only be made on Windows, until Swift cross-compiles` | Run sd-cli bundle on that platform. |
| `the profile needs tools that aren't on this system` | Install the tools listed, as section 10 says. |
| `Mac.URLSchemes has "…", which isn't a URL scheme` or `… which is the browser's, not the application's` | Give schemes of the application's own, such as `myapp`, made of ASCII letters, digits, `+`, `-` and `.`, starting with a letter. |
| `Mac.DocumentTypes[0] needs …`, `… isn't …` or `… which another type of the list has` | Correct the type that the number says, counting from 0, as section 4 says. `needs UTI` appears only for macOS, and `needs MIMEType` only for Linux. |
| `… MacOSIcon must be …`, `… WindowsIcon must be …`, `… FreeDesktopIcon must be …` | Give the icon one of the forms of section 6. |
| `… MacOSIcon has layers, which macOS takes only from a type's declaration` | The type has `Declaration: System`: give it an `.icns` file, or `auto`. |
| `… names …, which doesn't exist` | A path of the profile, such as `Icon` or an element of `Licenses.Copy`, is wrong; it's relative to the configuration file. |
| `… Licenses.Copy would write … from …, and … from …, into the same place` | Rename one of the files, or leave one out of `Copy`. |
| `the package has no SDBundlerMailbox, SDBundleMailbox or SDMailbox target` | With `sd-cli bundle mailbox`: declare one of them (section 8). |
| `… already exists: remove it, or replace it with --force`, `… already holds a distributable: replace it with --force` | Add `--force`, or choose another output directory. |
| `#GitTag needs a git tag` | Tag the commit, as in `git tag v1.0.0`. |
| `($VAR) needs the environment variable VAR, which isn't set` | Set the variable before running sd-cli bundle, or correct its name in the profile (section 5). |
| `the version, …, doesn't start with X.Y.Z` | Give `Version` three numbers, such as `1.0.0`; with `#GitTag`, give them to the tag, as in `git tag v1.0.0`. |
| `the package … has more than one executable, …: choose one with Product` | Add `Product` to the profile. |
| `Package.swift declares no macOS platform, and the package doesn't depend on a SwiftDuet whose manifest does` | Declare one in the package's `platforms`, such as `.macOS(.v12)`, or give the profile `MinimumSystemVersion`. |
| `… is deprecated: use … instead`, `… is deprecated, and is ignored because … replaces it` (warnings) | Move the value to the key that the message names. |
| `… PNGIcons.… must be a size in pixels that hicolor has` | Give the PNG for one of the sizes section 6 lists. |
| `… PNGIcons.… names …, which isn't a PNG`, `… of W by H pixels instead of N by N` | Give that size a PNG of exactly that width and height. |
| `… isn't a key a .desktop file can have` | Use letters, digits and `-` in the keys of `DesktopEntry`, with a locale in brackets, as in `Comment[pt]`. |
| `… is named Linux, a name with which Foundation doesn't find the application's resources …` (a warning) | Choose another output directory or `RootDirectory`, such as `MyApp-Linux` (section 4.4). |
| `… loads …, which ldd doesn't find, and must come with the system` (a warning) | A library the executable loads isn't in the build, the toolchain or the system's directories; the system that runs it must have it. |
| `… imports …, which isn't in the build, the toolchain or the system's directory, and must come with the system` (a warning) | The same on Windows: the system that runs it must have that DLL. |
| `the version, …, and BuildNumber, …, must be numbers of 65535 or less on Windows` | Windows's executables hold four numbers of 16 bits: give smaller ones. |
| `… Architectures has …, which wrappe can't pack for on this PC` | Use `Packaging: copy` or `static`, or bundle on a PC of that architecture (section 4.5). |
| `… Architectures has …, whose Swift DLLs aren't on this PC` | Add the redistributable for that architecture with Swift's installer, or use `Packaging: static`. |
| `… AddVisualC++Runtime needs the Visual C++ runtime for …` | Add the MSVC build tools for that architecture with Visual Studio's installer. |
| `… is for …, instead of …` | The build, or a DLL that it uses, is for another architecture than the one asked for: look for a prebuilt DLL among the package's dependencies. |
| `… can't take its resources: error …` | Windows couldn't change the executable, which another program, such as an antivirus or the application itself, may have open: try again. |
| `… ZipArchive needs FileName`, `… TapeArchive needs FileName` | Give the archive's name, with its extension, such as `MyApp.zip`. |
| `… FileName must be a file's name`, `… RootDirectory must be a file's name` | Give a name without `/`, and on Windows without `\ : * ? " < > \|` either, other than `.` and `..`. |
| `… Compress needs Compressor: xz or gz` | Add `Compressor` to `Compress`. |
| `… Level must be from … to …`, `… Level must be one of Optimal, Fastest, NoCompression` | Give a level the archive takes (section 4.7). |
| `… FileName is …, which doesn't end in …` (a warning) | Give the archive the extension of its kind, such as `.tar.xz` with `Compressor: xz`, unless the name is meant. |
| `swift build … failed` | The product doesn't build; the compiler's errors are above. |
