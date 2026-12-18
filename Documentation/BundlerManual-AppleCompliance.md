# sd-cli bundle — Apple compliance

This annex to the [user manual of sd-cli bundle](BundlerManual.md) is about what Apple requires of a macOS application, and the keys of `MacOSAppBundle` with which `sd-cli bundle` meets it: the channel the application reaches its users by, the entitlements and the usage descriptions, the privacy manifest, the signature, the provisioning profile, notarisation, the disk image, the installer package for the App Store, and the check of the bundle before it's signed. The other keys of `MacOSAppBundle`, the icon, the architectures, `Info.plist` and the zip, are in section 4.1 of the manual.

## 1. The channels

`Distribution` says how the application reaches its users, and so what the profile needs and how strict the checks are:

| `Distribution` | For | What it needs | What it makes |
|---|---|---|---|
| `Internal`, the default | The developer's own Mac | Nothing: a profile without `Distribution` makes the bundle as it always has. | The `.app`, signed if `Signature` says so. |
| `DeveloperID` | Other Macs, from the developer's site | `Signature` with a `Developer ID Application` certificate, and `Notarization`, without which it warns. | The `.app`, signed, notarised and stapled, in a `DiskImage` or a `ZipArchive` if you ask. |
| `AppStore` | The Mac App Store | `Signature` with an `Apple Distribution` certificate, `Signature.ProvisioningProfile`, `Category`, the App Sandbox, and an `InstallerPackage`, without which it warns. | An installer package, signed for App Store Connect. |

The bundle goes through a chain, of which the output directory gets the last link:

```text
Example.app → signed → notarised and stapled (Notarization) → Example.dmg (DiskImage), signed, notarised and stapled → Example.zip (ZipArchive)
Example.app → signed for the App Store → Example.pkg (InstallerPackage) → Example.zip (ZipArchive)
```

`DiskImage` and `InstallerPackage` are links of their own, and a bundle goes in one of them at most. `ZipArchive` is always the last link: with a disk image or a package, it zips that, and without one, the bundle.

```yaml
"Release: Mac":
  MacOSAppBundle:
    Distribution: DeveloperID
    Signature:
      Identity: "Developer ID Application: Example (ABCDE12345)"
    Notarization:
      KeychainProfile: Example
    DiskImage:
      FileName: Example-#GitTag.dmg

"Store: Mac":
  MacOSAppBundle:
    Distribution: AppStore
    Category: public.app-category.productivity
    Capabilities:
      NetworkClient: true
    Signature:
      Identity: "Apple Distribution: Example (ABCDE12345)"
      ProvisioningProfile: Store.provisionprofile
    InstallerPackage:
      FileName: Example.pkg
      Identity: "3rd Party Mac Developer Installer: Example (ABCDE12345)"
```

### 1.1 The rules of each channel

With `Internal`, nothing is required, and the compliance check gives only warnings. `Notarization` and `InstallerPackage` get a warning, since they're for the other channels, which also check the rest of the profile for them.

With `DeveloperID`:

- `Signature` is required, with a `Developer ID Application` certificate, or a certificate's SHA-1 hash, whose kind its name doesn't tell;
- `InstallerPackage` is an error: outside the App Store, the bundle goes in a `DiskImage` or a `ZipArchive`;
- without `Notarization`, a warning: Gatekeeper won't open the application on other Macs until the user allows it in System Settings.

With `AppStore`:

- `Signature` is required, with an `Apple Distribution` or a `3rd Party Mac Developer Application` certificate, or a hash, and `Signature.ProvisioningProfile`, a Mac App Store profile;
- `Category` is required, since the App Store files the application under it;
- the application runs in the App Sandbox: `Capabilities.Sandbox` is `true` without being said, and `false` is an error;
- `Notarization` and `DiskImage` are errors, since the App Store checks what it's sent itself, and takes a package;
- `InstallerPackage` needs `Identity`, a `3rd Party Mac Developer Installer` or a `Mac Installer Distribution` certificate; without `InstallerPackage`, a warning, since App Store Connect takes packages;
- SwiftDuet's `ApplePrivateAPIs` trait is an error, since the App Store doesn't allow Apple's private APIs. sd-cli bundle reads it from the traits of the SwiftDuet the package resolves, whether `Traits` or `Package.swift` turns it on.

## 2. `Capabilities`

The App Sandbox keeps an application from the network, the user's files and devices unless its entitlements say it needs them; the hardened runtime, which notarisation requires, does the same for the cameras, the microphones and personal information. And the system asks the user before giving an application their camera, their location or their contacts, showing a text that the application gives in its `Info.plist`, its usage description; without it, macOS ends the application when it asks.

`Capabilities` says what the application needs, and sd-cli bundle writes the entitlements and the usage descriptions:

```yaml
MacOSAppBundle:
  Capabilities:
    Sandbox: true
    NetworkClient: true
    UserSelectedFiles: ReadWrite
    Camera: To scan the code on your ticket.
```

| Key | Value | Entitlements in the App Sandbox | Entitlements outside it | `Info.plist` |
|---|---|---|---|---|
| `Sandbox` | `true` or `false`; `false` by default, `true` with `AppStore` | `com.apple.security.app-sandbox` | | |
| `NetworkClient` | `true` or `false` | `com.apple.security.network.client` | none | |
| `NetworkServer` | `true` or `false` | `com.apple.security.network.server` | none | |
| `Printing` | `true` or `false` | `com.apple.security.print` | none | |
| `USB` | `true` or `false` | `com.apple.security.device.usb` | none | |
| `UserSelectedFiles` | `ReadOnly` or `ReadWrite` | `com.apple.security.files.user-selected.read-only` or `.read-write` | none | |
| `Downloads` | `ReadOnly` or `ReadWrite` | `com.apple.security.files.downloads.…` | none | |
| `Pictures`, `Music`, `Movies` | `ReadOnly` or `ReadWrite` | `com.apple.security.assets.pictures.…`, `.music.…`, `.movies.…` | none | |
| `Camera` | its usage description | `com.apple.security.device.camera` | the same | `NSCameraUsageDescription` |
| `Microphone` | its usage description | `com.apple.security.device.audio-input` and `com.apple.security.device.microphone` | `com.apple.security.device.audio-input` | `NSMicrophoneUsageDescription` |
| `Location` | its usage description | `com.apple.security.personal-information.location` | the same | `NSLocationUsageDescription`, `NSLocationWhenInUseUsageDescription` |
| `Contacts` | its usage description | `com.apple.security.personal-information.addressbook` | the same | `NSContactsUsageDescription` |
| `Calendars` | its usage description | `com.apple.security.personal-information.calendars` | the same | `NSCalendarsUsageDescription`, `NSCalendarsFullAccessUsageDescription` |
| `Photos` | its usage description | `com.apple.security.personal-information.photos-library` | the same | `NSPhotoLibraryUsageDescription` |
| `AppleEvents` | its usage description | `com.apple.security.automation.apple-events` | the same | `NSAppleEventsUsageDescription` |
| `Bluetooth` | its usage description | `com.apple.security.device.bluetooth` | none | `NSBluetoothAlwaysUsageDescription` |

Each entitlement is `true`. A page that asks for the camera or the microphone with `getUserMedia` needs `Camera` or `Microphone`, since the system asks for the application. `UserSelectedFiles` covers what the user chooses in `Desktop.shared`'s file dialogs; `NetworkServer` covers `LoopbackRedirect`'s listener; `NetworkClient`, a page of the web, or the application's own requests. A page of the application, from its resources or a cassette, needs no entitlement.

Outside the App Sandbox, the capabilities that only it restricts, from `NetworkClient` to `Movies`, have no effect, and get a warning. In it, `AppleEvents` also needs the applications it sends events to, in `com.apple.security.scripting-targets` or `com.apple.security.temporary-exception.apple-events`, which go in the file of `Signature.Entitlements`; it gets a warning.

`Capabilities` needs `Signature`, since entitlements are part of the signature; `Identity: -` signs ad hoc, which is enough on the developer's Mac. A usage description goes into `Info.plist` before the keys of `InfoPlist`, which can replace it. An empty usage description is an error.

## 3. `PrivacyManifest`

Apple asks every application that calls one of its [required-reason APIs](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api), such as `UserDefaults` or `ProcessInfo.systemUptime`, to say why in a privacy manifest, `PrivacyInfo.xcprivacy`, which also says whether it tracks the user and what data it collects. Apple requires the reasons of applications for iOS, iPadOS, tvOS, visionOS and watchOS, not yet of those for macOS, but the manifest is where an App Store application declares the data it collects.

SwiftDuet calls some of these APIs itself, on the application's behalf, and declares them in its `PrivacyManifests` directory, which [its README](../PrivacyManifests/README.md) describes: `UserDefaults` for `Desktop.shared.userSettings`, and the system's boot time to measure time between events. sd-cli bundle merges the declarations of the SwiftDuet modules that the application links with the application's own, and writes the result to `Contents/Resources/PrivacyInfo.xcprivacy`. A bundle that depends on SwiftDuet always has one, even without `PrivacyManifest`, and one whose profile gives `PrivacyManifest` has one even if it declares nothing, which says so.

`PrivacyManifest` gives the application's own declarations, as a dictionary:

```yaml
MacOSAppBundle:
  PrivacyManifest:
    Tracking: false
    TrackingDomains: []
    CollectedDataTypes:
      - Type: NSPrivacyCollectedDataTypeEmailAddress
        Linked: true
        Tracking: false
        Purposes: [NSPrivacyCollectedDataTypePurposeAppFunctionality]
    AccessedAPITypes:
      FileTimestamp: [C617.1]
```

or as a file, relative to the configuration file, such as one that Xcode made:

```yaml
MacOSAppBundle:
  PrivacyManifest: Privacy/PrivacyInfo.xcprivacy
```

| Key | Default | Meaning |
|---|---|---|
| `Tracking` | `false` | Whether the application uses data for tracking, `NSPrivacyTracking`. |
| `TrackingDomains` | | The domains it connects to for tracking, `NSPrivacyTrackingDomains`. |
| `CollectedDataTypes` | | A list of the kinds of data it collects, `NSPrivacyCollectedDataTypes`: each a dictionary with `Type`, such as `NSPrivacyCollectedDataTypeEmailAddress`, `Linked` and `Tracking`, `false` by default, and `Purposes`, a list. |
| `AccessedAPITypes` | | A dictionary of the categories of required-reason APIs the application calls, each with the list of its reasons, `NSPrivacyAccessedAPITypes`. |

The categories are `FileTimestamp`, `SystemBootTime`, `DiskSpace`, `ActiveKeyboards` and `UserDefaults`, which stand for Apple's names, such as `NSPrivacyAccessedAPICategoryFileTimestamp`, which are also accepted. The reasons are Apple's codes, such as `C617.1`, from [its list](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons). A category that isn't one of these is an error, and so is one without reasons.

The merge tracks if either manifest does, and joins the domains, the kinds of data and the reasons without repeating them; a kind of data that both collect is linked or tracking if either says so, for the purposes of both.

## 4. `Signature`

Without `Signature`, the bundle isn't signed, which is enough to run it on the Mac it was made on: the linker already signs the executable and the libraries, ad hoc. With it, sd-cli bundle signs the libraries in `Contents/Frameworks` and then the bundle with `codesign` when it's complete, and checks the signature with `codesign --verify --strict`. The entitlements are the executable's only.

| Key | Default | Meaning |
|---|---|---|
| `Identity` | required | `-` for an ad-hoc signature, with no certificate; or the name or hash of a certificate in the keychain, such as `Developer ID Application: Example (TEAMID)`, which sd-cli bundle checks with `security find-identity` before building. |
| `Entitlements` | | An `.entitlements` file, whose keys go over those of `Capabilities`, key by key. |
| `ProvisioningProfile` | | A provisioning profile, a `.provisionprofile` file, which the bundle carries as `Contents/embedded.provisionprofile` (section 4.1). |
| `HardenedRuntime` | `true` with a certificate, `false` ad hoc | Whether to sign with the hardened runtime, `--options runtime`, which notarisation requires. |
| `Timestamp` | `true` with a certificate, `false` ad hoc | Whether to ask Apple's server for a secure timestamp. An ad-hoc signature can't have one. |

```yaml
"Release: Mac":
  MacOSAppBundle:
    Signature:
      Identity: "Developer ID Application: Example (ABCDE12345)"
      Entitlements: App.entitlements
```

The bundle is signed with one file of entitlements, which sd-cli bundle writes: those of `Capabilities`, then those of `Entitlements` over them, then, with a provisioning profile, the application's and the team's identifiers, `com.apple.application-identifier` and `com.apple.developer.team-identifier`, unless `Entitlements` gives them.

### 4.1 The provisioning profile

Some entitlements, such as iCloud's, push notifications, associated domains or the keychain's access groups, need Apple's permission, which a provisioning profile gives: it names the team, the application identifier, the certificates that may sign with it, and the entitlements it allows. The App Store needs one in every application. You make it on the Certificates, Identifiers & Profiles page of Apple's developer site, for the `AppID`, and download it.

Before building, sd-cli bundle decodes it with `security cms -D`, and checks that:

- it's for macOS;
- it's of the kind the channel needs: a Mac App Store profile with `AppStore`, a Developer ID profile with `DeveloperID`; with `Internal`, any, a development profile included;
- it hasn't expired;
- it's for the `AppID`, prefixed by the team, `ABCDE12345.org.example.app`, or for a wildcard that covers it, `ABCDE12345.*`;
- it includes the certificate of `Identity`;
- it allows every entitlement the bundle is signed with, other than the `com.apple.security` ones, of the sandbox and the hardened runtime, which need no permission. A value of the profile that ends in `*` covers any value that starts with what comes before it.

A provisioning profile needs a certificate: with `Identity: -`, it's an error.

## 5. `Notarization`

With `Notarization`, sd-cli bundle notarises the signed bundle: it zips it with `ditto`, sends it to Apple's notary service with `notarytool`, waits for the answer, and staples the ticket to the bundle with `stapler`, so that Gatekeeper opens it on other Macs without asking Apple's server. With a `DiskImage`, it then does the same with the image, which it sends as it is. Notarisation needs a signature that Apple accepts: a `Developer ID Application` certificate, which sd-cli bundle requires with `DeveloperID`, and warns about otherwise, with the hardened runtime and a secure timestamp, which are the defaults with a certificate; an ad-hoc signature, `HardenedRuntime: false` or `Timestamp: false` are errors.

The credentials never go in the file. They're a profile of the keychain, which you make once on each Mac with `xcrun notarytool store-credentials`, or an App Store Connect API key, whose `.p8` file stays out of the repository, as on a CI machine, which writes it from a secret before running sd-cli bundle. sd-cli bundle checks them with `notarytool history` before building.

| Key | Default | Meaning |
|---|---|---|
| `KeychainProfile` | | The name of the profile that `xcrun notarytool store-credentials` made, with an Apple ID and an app-specific password, or with an API key. |
| `Keychain` | the default keychain | With `KeychainProfile`, the keychain file that holds it. |
| `APIKey` | | An App Store Connect API key's `.p8` file, instead of `KeychainProfile`. |
| `APIKeyID` | required with `APIKey` | The key's ID. |
| `APIIssuer` | | The issuer's ID, a UUID, which a team's key needs and an individual key doesn't have. |
| `Timeout` | as long as it takes | How long to wait for the service's answer, in seconds, or followed by `s`, `m` or `h`, such as `30m`. The submission goes on after it, and sd-cli bundle stops with its ID. |
| `Staple` | `true` | Whether to staple the ticket to the bundle, and to the disk image. Without it, Gatekeeper asks Apple's server the first time the application opens. |

```yaml
"Signed: Mac":
  MacOSAppBundle:
    Distribution: DeveloperID
    Signature:
      Identity: "Developer ID Application: Example (ABCDE12345)"

"Release: Signed":
  MacOSAppBundle:
    Notarization:
      KeychainProfile: Example           # xcrun notarytool store-credentials Example

"CI: Signed":
  MacOSAppBundle:
    Notarization:
      APIKey: AuthKey.p8                 # written from a secret, never committed
      APIKeyID: ABCDE12345
      APIIssuer: 69a6de7e-0000-47e3-e053-5b8c7c11a4d1
```

When the service doesn't accept the bundle, sd-cli bundle stops with the issues of its log, each with its file.

## 6. `DiskImage`

A disk image is how an application outside the App Store usually reaches its users: they open it, and drag the application onto the link to `/Applications` beside it. With `DiskImage`, sd-cli bundle copies the finished bundle, signed, notarised and stapled, with `ditto`, which keeps its signature, into a folder with that link, and makes a compressed, read-only APFS image of it, `ULFO`, with `diskutil image create from`, which needs a macOS whose `diskutil` has the `image` command, outside a sandbox; sd-cli bundle checks it before building. With a certificate in `Signature`, it signs the image with it, and with `Notarization`, it notarises the image and staples its ticket to it, as it did the bundle.

| Key | Default | Meaning |
|---|---|---|
| `FileName` | required | The image's name, such as `Example.dmg`, which the output directory gets instead of the bundle, or which `ZipArchive` zips. A name that doesn't end in `.dmg` gets a warning. |
| `VolumeName` | the profile's `Name` | The name of the volume that the image mounts as, which the Finder shows. |
| `ApplicationsLink` | `true` | Whether the image has the link to `/Applications`. |
| `Copy` | | A list of files and directories to copy to the image's root, beside the bundle, relative to the configuration file: a file is copied under its own name, and a directory's contents, subdirectories included, go directly into the root, without the directory's name. |

```yaml
MacOSAppBundle:
  Distribution: DeveloperID
  DiskImage:
    FileName: Example-#GitTag.dmg        # Example-1.2.0.dmg, with git's macros (section 5 of the manual)
    Copy:
      - Distribution/ReadMe.rtf          # goes into the root as ReadMe.rtf
      - Distribution/DiskImage           # its contents, such as Licenses/, go into the root
```

Every path of `Copy` must exist, and two files that would be written to the same place, whatever the case of their letters, or one of them and the bundle or the link to `/Applications`, are an error that names both, checked before building. As with any list, a profile's `Copy` replaces its parents' whole.

### 6.1 The window's layout

The Finder keeps how a folder's window looks in a hidden file, `.DS_Store`: the window's size and place, whether its toolbar and sidebar show, its background, the size of the icons and of their labels, and where each icon is. A disk image whose root has one opens in a window laid out as it says, with, usually, a picture behind the icons in a hidden folder, `.background`. `Copy` takes them as any other files, hidden ones included:

```yaml
DiskImage:
  FileName: Example.dmg
  Copy:
    - Distribution/DiskImage           # .DS_Store and .background/Background.png go into the root
```

`diskutil image create from` leaves `.DS_Store` out of the image it makes from a folder, so, when `Copy` has one, sd-cli bundle makes a writable image first, a sparse bundle, mounts it without showing it in the Finder, copies the `.DS_Store` files into it, ejects it and converts it to the compressed image. Mounting an image needs a session that can, outside a sandbox, such as the command plugin's.

The `.DS_Store` names the icons by their files' names, and the background by its place in the volume, so it fits only an image whose names are those it was made with: the volume's, `VolumeName`, the bundle's, `Name.app`, the link's, `Applications`, and those of the other files. To make one, lay out an image of the application in the Finder and keep what it writes:

1. Make the disk image with sd-cli bundle, with `Copy` naming the background and any other files, but no `.DS_Store` yet.
2. Make a writable copy of it, and mount it: `diskutil image create from --format UDSB Example.dmg Layout.sparsebundle`, then `open Layout.sparsebundle`.
3. In the Finder, in the volume's window, arrange the icons, and choose the window's size, the icons' size and the background with View › Show View Options; a picture in `.background`, a hidden folder, can be chosen with ⇧⌘G and its path.
4. Close the window, so that the Finder writes `.DS_Store`, then copy it out of the volume, such as with `cp /Volumes/Example/.DS_Store Distribution/DiskImage/`, and eject the volume.

The next disk image that sd-cli bundle makes opens as laid out.

`DiskImage` is for `DeveloperID` and `Internal`; with `AppStore`, it's an error. A bundle doesn't go in a disk image and an installer package.

## 7. `InstallerPackage`

App Store Connect takes an application in an installer package, which installs it in `/Applications`. With `InstallerPackage`, sd-cli bundle makes one of the finished bundle with `productbuild --component`, signed with the installer certificate of `Identity`, which it checks with `security find-identity` before building.

| Key | Default | Meaning |
|---|---|---|
| `FileName` | required | The package's name, such as `Example.pkg`, which the output directory gets instead of the bundle, or which `ZipArchive` zips. A name that doesn't end in `.pkg` gets a warning. |
| `Identity` | unsigned; required with `AppStore` | The installer certificate, a `3rd Party Mac Developer Installer` or a `Mac Installer Distribution` one, which App Store Connect requires. |

You send the package to App Store Connect with Apple's Transporter, or with `xcrun altool --upload-package`, which sd-cli bundle doesn't do. `xcrun altool --validate-app -f Example.pkg -t macos` checks it first, with the same credentials.

## 8. A zip of the disk image or the package

`ZipArchive`, which section 4.7 of the manual describes, is the last link of the chain: with a `DiskImage` or an `InstallerPackage`, it zips the image or the package, which is then the only file in the zip; without them, the bundle. The output directory gets the zip, and nothing else.

```yaml
MacOSAppBundle:
  DiskImage:
    FileName: Example.dmg
  ZipArchive:
    FileName: Example.zip                # Example.zip holds Example.dmg
```

## 9. The compliance check

After it assembles the bundle, and before it signs it, sd-cli bundle checks it against Apple's rules:

- **The required-reason APIs.** It lists the symbols that the executable and the libraries in `Contents/Frameworks` import, with `nm -u`, and their Objective-C selectors, with `otool`, and looks for Apple's required-reason APIs among them, such as `stat`, `mach_absolute_time`, `NSUserDefaults` or `systemUptime`. A category that the privacy manifest doesn't declare gets a warning with the APIs that use it, and the key to add, such as `PrivacyManifest.AccessedAPITypes.FileTimestamp`. A warning, and not an error, because Apple doesn't yet require the reasons of macOS applications.
- **The usage descriptions.** Each entitlement for which the system asks the user, such as `com.apple.security.device.camera`, needs its usage description in `Info.plist`, such as `NSCameraUsageDescription`, whether it comes from `Capabilities` or from the file of `Entitlements`. Without it, macOS ends the application when it asks, so it's an error with `DeveloperID` and `AppStore`, and a warning with `Internal`.
- **The property lists.** `Info.plist`, the privacy manifest and the entitlements must be valid, as `plutil -lint` says: an error with `DeveloperID` and `AppStore`, a warning with `Internal`.

The errors stop sd-cli bundle, with all of them in one message. `--apple-compliance-check false` turns the check off, with one warning to say so; the rules of section 1.1 and the errors of `Capabilities` are part of reading the profile, and still apply. The option has no effect on Windows and Linux.

```bash
swift run sd-cli bundle -p Mac -o Distributables --apple-compliance-check false
```

## 10. The tools

Besides those that section 10 of the manual lists, sd-cli bundle needs these on macOS, and checks every one the profile needs before building:

| Tool | When | Where it comes from |
|---|---|---|
| `codesign` | `Signature` | macOS. |
| `security` | `Signature` with a certificate, `InstallerPackage` with `Identity` | macOS. |
| `nm`, `otool` | the compliance check | Xcode's Command Line Tools. |
| `plutil` | the compliance check | macOS. |
| `ditto` | `Notarization`, `DiskImage` | macOS. |
| `notarytool` | `Notarization` | Xcode or its Command Line Tools, found with `xcrun`. |
| `stapler` | `Notarization` with `Staple: true` | Xcode or its Command Line Tools, found with `xcrun`. |
| `diskutil` | `DiskImage` | macOS, in `/usr/sbin`, with its `image` command. |
| `productbuild` | `InstallerPackage` | macOS. |

## 11. Errors

| Error | What to do |
|---|---|
| `the signing identity "…" isn't in the keychain` | Install the certificate, or correct its name; `security find-identity -v -p codesigning` lists those that can sign. |
| `the installer identity "…" of InstallerPackage isn't in the keychain` | Install the installer certificate, or correct its name; `security find-identity -v` lists them. |
| `… Notarization needs credentials`, `… has KeychainProfile and APIKey`, `… APIKey needs APIKeyID` | Give a `KeychainProfile`, or an `APIKey` with its `APIKeyID`, but not both. |
| `… Notarization needs Signature with a Developer ID Application certificate`, `… needs the hardened runtime`, `… needs a secure timestamp` | Sign with a certificate, and leave `HardenedRuntime` and `Timestamp` at their defaults. |
| `Apple's notary service doesn't accept the credentials of Notarization` | Make the keychain's profile again with `xcrun notarytool store-credentials`, or check the API key, its ID and its issuer. |
| `the notary service didn't accept …: the submission … is Invalid`, with its issues | Fix what the issues say, usually a binary signed without the hardened runtime or a timestamp, and make the bundle again. |
| `the notary service hadn't answered about the submission … when the Timeout of Notarization ran out` | Wait with `xcrun notarytool wait <ID>`, and staple with `xcrun stapler staple`, or give a longer `Timeout`. |
| `… Distribution: DeveloperID needs Signature with a Developer ID Application certificate`, `… needs a Developer ID Application certificate, and the signing identity is …` | Sign with a `Developer ID Application` certificate. |
| `… Distribution: AppStore needs Signature with an Apple Distribution certificate …`, `… needs an Apple Distribution certificate …` | Sign with an `Apple Distribution` or a `3rd Party Mac Developer Application` certificate. |
| `… Distribution: AppStore needs Signature.ProvisioningProfile` | Make a Mac App Store profile for the `AppID` on Apple's developer site, download it, and name it in `ProvisioningProfile`. |
| `… Distribution: AppStore needs Category` | Give `Category`, such as `public.app-category.productivity`. |
| `… Distribution: AppStore runs in the App Sandbox: remove Sandbox: false from Capabilities` | Remove it: the App Store requires the sandbox. |
| `… Notarization is for Distribution: DeveloperID`, `… DiskImage is for Distribution: DeveloperID or Internal`, `… InstallerPackage is for Distribution: AppStore` | Remove the key, or choose the channel it's for. |
| `… InstallerPackage needs Identity with Distribution: AppStore`, `… InstallerPackage.Identity needs a 3rd Party Mac Developer Installer certificate …` | Sign the package with a `3rd Party Mac Developer Installer` or a `Mac Installer Distribution` certificate. |
| `… Distribution: AppStore can't have SwiftDuet's ApplePrivateAPIs trait` | Remove `ApplePrivateAPIs` from `Traits`, or from SwiftDuet's traits in `Package.swift`. |
| `… has DiskImage and InstallerPackage: a bundle goes in one of them` | Keep one of them. |
| `… DiskImage.Copy would write … from …, and … from …, into the same place` | Rename one of the files, or leave one out of `Copy`. |
| `… Capabilities needs Signature, since entitlements are part of it` | Add `Signature`; `Identity: -` signs ad hoc. |
| `… Capabilities.… needs the text that tells the user why the application uses it` | Give the usage description, which the system shows when it asks the user. |
| `… Capabilities.… must be one of ReadOnly, ReadWrite`, `… must be true or false` | Give the value that section 2 says. |
| `… PrivacyManifest.AccessedAPITypes.… isn't a category of Apple's required-reason APIs` | Use one of `FileTimestamp`, `SystemBootTime`, `DiskSpace`, `ActiveKeyboards` or `UserDefaults`. |
| `… PrivacyManifest.AccessedAPITypes.… needs a list of reasons` | Give Apple's codes, such as `[C617.1]`, none of them empty. |
| `… PrivacyManifest.CollectedDataTypes[…] needs Type` | Give the kind of data, such as `NSPrivacyCollectedDataTypeEmailAddress`. |
| `… isn't a property list`, `… isn't a provisioning profile`, `… Signature.Entitlements, …, isn't a property list of entitlements` | Check the file that the key names. |
| `… Signature.ProvisioningProfile, …, needs a certificate in Identity` | Sign with a certificate, which the profile names. |
| `… ProvisioningProfile, "…", is for …, not for macOS`, `… is a development profile, and Distribution: … needs …` | Make a profile for macOS, of the kind the channel needs. |
| `… ProvisioningProfile, "…", expired on …` | Download the profile again from Apple's developer site. |
| `… ProvisioningProfile, "…", is for …, and the AppID is …` | Use the profile of the `AppID`, or change the `AppID`. |
| `… ProvisioningProfile, "…", doesn't include the certificate of the signing identity` | Make the profile again with that certificate, or sign with one it includes. |
| `… ProvisioningProfile, "…", doesn't allow …` | Add the capability to the identifier on Apple's developer site and download the profile again, or remove the entitlement. |
| `… DiskImage needs diskutil image create from, which doesn't run here`, with what `diskutil` says | On a macOS whose `diskutil` hasn't got the `image` command, make the disk image on a newer macOS; inside a sandbox, such as the command plugin's, run `swift run sd-cli bundle` instead. |
| `the bundle doesn't follow Apple's rules for Distribution: …`, with the findings | Fix each finding: give the missing usage descriptions, or correct the property lists. `--apple-compliance-check false` skips the check. |
| `the bundle calls …, of the required-reason APIs of …, which its privacy manifest doesn't declare` (a warning) | Add the category, with its reasons, to `PrivacyManifest.AccessedAPITypes`. |
| `the bundle has the entitlement … without … in its Info.plist` (a warning with `Internal`) | Give its text in `Capabilities`, or in `InfoPlist`. |
| `… has …, which only the App Sandbox restricts` (a warning) | Add `Sandbox: true`, or remove the capabilities. |
