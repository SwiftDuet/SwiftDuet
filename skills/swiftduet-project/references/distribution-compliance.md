# SwiftDuet Distribution & Compliance Reference (macOS & Windows)

Tier-2 reference for `swiftduet-project`. Load when configuring macOS signing, notarization, App Store compliance, capabilities, privacy manifests, DMG/PKG containers, Windows Authenticode signing, MSIX packages, or Flatpaks.

## 1. macOS `Distribution` Channels & Pipeline

Pipeline (output dir receives only the last enabled link):
- `DeveloperID` / `Internal`: `App.app → sign → notarize+staple → App.dmg (DiskImage, sign+notarize+staple) → App.zip (ZipArchive)`
- `AppStore`: `App.app → sign → App.pkg (InstallerPackage, signed) → App.zip (ZipArchive)`

`DiskImage` and `InstallerPackage` are mutually exclusive.

| `Distribution` | Required Keys | Forbidden / Warnings |
|---|---|---|
| `Internal` (default) | None | `Notarization` and `InstallerPackage` warn; compliance check emits warnings only. |
| `DeveloperID` | `Signature` (`Developer ID Application` cert or SHA-1 hash) | `InstallerPackage` = **error**. Missing `Notarization` = warning. |
| `AppStore` | `Signature` (`Apple Distribution` or `3rd Party Mac Developer Application` cert/hash), `Signature.ProvisioningProfile` (Mac App Store profile), `Category`, `Capabilities.Sandbox` (defaults `true`) | `Sandbox: false`, `Notarization`, `DiskImage`, and SwiftDuet `ApplePrivateAPIs` trait = **errors**. Missing `InstallerPackage` = warning; `InstallerPackage` requires `Identity` (`3rd Party Mac Developer Installer` or `Mac Installer Distribution`). |

## 2. macOS `Capabilities` (Entitlements & Usage Descriptions)
Requires `Signature` (`Identity: "-"` is valid for ad-hoc local testing). Non-sandboxed profiles warn on sandbox-only capabilities (`NetworkClient`..`Movies`). Empty usage description strings are errors.

| Key | Value | Sandbox Entitlement(s) | Non-Sandbox Entitlement(s) | `Info.plist` Key(s) |
|---|---|---|---|---|
| `Sandbox` | `bool` | `com.apple.security.app-sandbox` | — | — |
| `NetworkClient` | `bool` | `com.apple.security.network.client` | — | — |
| `NetworkServer` | `bool` | `com.apple.security.network.server` | — | — |
| `Printing` | `bool` | `com.apple.security.print` | — | — |
| `USB` | `bool` | `com.apple.security.device.usb` | — | — |
| `UserSelectedFiles` | `ReadOnly`\|`ReadWrite` | `com.apple.security.files.user-selected.{read-only,read-write}` | — | — |
| `Downloads` | `ReadOnly`\|`ReadWrite` | `com.apple.security.files.downloads.{read-only,read-write}` | — | — |
| `Pictures`, `Music`, `Movies` | `ReadOnly`\|`ReadWrite` | `com.apple.security.assets.{pictures,music,movies}.{read-only,read-write}` | — | — |
| `Camera` | usage string | `com.apple.security.device.camera` | same | `NSCameraUsageDescription` |
| `Microphone` | usage string | `com.apple.security.device.audio-input`, `.device.microphone` | `...audio-input` | `NSMicrophoneUsageDescription` |
| `Location` | usage string | `com.apple.security.personal-information.location` | same | `NSLocationUsageDescription`, `NSLocationWhenInUseUsageDescription` |
| `Contacts` | usage string | `com.apple.security.personal-information.addressbook` | same | `NSContactsUsageDescription` |
| `Calendars` | usage string | `com.apple.security.personal-information.calendars` | same | `NSCalendarsUsageDescription`, `NSCalendarsFullAccessUsageDescription` |
| `Photos` | usage string | `com.apple.security.personal-information.photos-library` | same | `NSPhotoLibraryUsageDescription` |
| `AppleEvents` | usage string | `com.apple.security.automation.apple-events` (warns: also add target apps in `Signature.Entitlements`) | same | `NSAppleEventsUsageDescription` |
| `Bluetooth` | usage string | `com.apple.security.device.bluetooth` | — | `NSBluetoothAlwaysUsageDescription` |

SwiftDuet mapping: `FileDialog` → `UserSelectedFiles`; `LoopbackRedirect` → `NetworkServer`; web `fetch`/`WebSitePage` → `NetworkClient`; `getUserMedia` → `Camera`/`Microphone`; bundled/cassette pages need no network entitlement.

## 3. macOS `PrivacyManifest`
SwiftDuet automatically merges its linked modules' `.xcprivacy` declarations (`UserDefaults`, `SystemBootTime`) with the profile's `PrivacyManifest` into `Contents/Resources/PrivacyInfo.xcprivacy`. Accepts either a file path (`Privacy/PrivacyInfo.xcprivacy`) or a dictionary:
- `Tracking` (`bool`, default `false`), `TrackingDomains` (`[String]`)
- `CollectedDataTypes`: list of `{ Type*, Linked: false, Tracking: false, Purposes: [...] }`
- `AccessedAPITypes`: map of category → non-empty list of Apple reason codes (e.g., `FileTimestamp: [C617.1]`). Valid categories: `FileTimestamp`, `SystemBootTime`, `DiskSpace`, `ActiveKeyboards`, `UserDefaults` (full `NSPrivacyAccessedAPICategory*` names also accepted).

## 4. macOS `Signature`, `Notarization`, `DiskImage`, `InstallerPackage`
- **`Signature`:**
  - `Identity`* (`"-"` ad-hoc, or keychain cert name/SHA-1 verified via `security find-identity`), `Entitlements` (`.entitlements` file overlaid over `Capabilities`), `ProvisioningProfile` (`.provisionprofile` embedded at `Contents/embedded.provisionprofile`; incompatible with `Identity: "-"`), `HardenedRuntime` (default `true` w/ cert, `false` ad-hoc), `Timestamp` (default `true` w/ cert, `false` ad-hoc).
  - Pre-build `ProvisioningProfile` checks (via `security cms -D`): macOS platform, matches channel type, unexpired, matches `<TEAM>.<AppID>` or wildcard, contains `Identity` cert, authorizes every non-`com.apple.security.*` entitlement.
  - Signing order: `Contents/Frameworks/*` → bundle → `codesign --verify --strict`.
- **`Notarization`:**
  - Requires `Developer ID Application` cert, `HardenedRuntime: true`, `Timestamp: true`. Verified pre-build via `notarytool history`.
  - Credentials (mutually exclusive): `KeychainProfile` (+ optional `Keychain`) **OR** `APIKey` (`.p8` path) + `APIKeyID` (+ `APIIssuer` for team keys).
  - Optional: `Timeout` (seconds or `30m`/`1h`), `Staple` (`true` default).
- **`DiskImage`:**
  - `FileName`* (`.dmg`), `VolumeName` (default `Name`), `ApplicationsLink` (`true`), `Copy` (files/dirs placed at DMG root; includes hidden `.DS_Store` & `.background/`).
  - Uses `diskutil image create from` (`ULFO` compressed APFS; uses sparsebundle mount if `Copy` contains `.DS_Store`). **Cannot run inside SwiftPM command plugin sandbox** → invoke via `swift run sd-cli bundle`.
- **`InstallerPackage`:**
  - `FileName`* (`.pkg`), `Identity` (required for `AppStore`). Built with `productbuild --component`. Upload separately via Transporter or `xcrun altool --upload-package`.
- **Pre-sign compliance check (`--apple-compliance-check true|false`, default `true`):**
  - Scans imported symbols (`nm -u`, `otool`) for undeclared required-reason APIs (warning).
  - Checks usage descriptions for every protected entitlement (`DeveloperID`/`AppStore`: error; `Internal`: warning).
  - Validates `Info.plist`, privacy manifest, and entitlements with `plutil -lint` (`DeveloperID`/`AppStore`: error; `Internal`: warning).

## 5. Windows `WindowsExeFolder.Signature` (Authenticode)
Signs `.exe` and unsigned `.dll`s in one `signtool sign /fd SHA256` call (after embedding resources/manifest; with `Packaging: wrappe`, signs unpacked binaries first and then the packed executable). Already-signed DLLs (e.g., VC++ runtime) keep their signatures. Any `signtool` warning aborts the build.

Choose **exactly one** certificate source:
| Source | Keys | Notes |
|---|---|---|
| Store by thumbprint | `Thumbprint` (40 hex SHA-1), `MachineStore` (`false`) | Strips spaces / hidden RTL marks from cert dialog copy |
| Store by subject | `Subject`, `MachineStore` (`false`) | Partial or full subject match |
| PFX file | `File`, `Password` | Always pass `Password: ($ENV_VAR)` (redacted in logs) |
| Microsoft Artifact Signing | `ArtifactSigning: { Metadata, Dlib }` | Requires `Timestamp: true` (3-day certs), `signtool` ≥ 10.0.22621.755 (not 10.0.20348), .NET 8 Runtime |

Timestamp keys: `Timestamp` (`true` default), `TimestampServer` (default `http://timestamp.digicert.com`, or `http://timestamp.acs.microsoft.com` with `ArtifactSigning`; rejected when `Timestamp: false`).

## 6. Windows `WindowsExeFolder.MSIX` (MSIX, MSIXBundle & Microsoft Store)
Output dir receives only the package. `FileName` extension decides: `.msix` = one architecture; `.msixbundle` = one or more of `Architectures`.

| Key | Default |
|---|---|
| `FileName`* | `.msix` or `.msixbundle` |
| `Distribution` | `Sideload` (`Sideload`\|`Store`) |
| `Publisher`* | Distinguished name. `Sideload`: EXACTLY the subject of `Signature`'s certificate. `Store`: from Partner Center |
| `PublisherDisplayName` | `CompanyName` (required if absent) |
| `IdentityName` | `AppID`; 3–50 ASCII letters, digits, `.`, `-` (no `_`). `Store`: from Partner Center |
| `Description` | `FileDescription`, else `Name` |
| `MinimumSystemVersion` | `10.0.19041.0` (also the minimum) |

- **Errors:** missing top-level `Icon` (PNG; `Ico` isn't enough), `Packaging: wrappe`, `Packaging: static` in debug, `ZipArchive`, `Sideload` without `Signature`, `Store` with version `0.y.z`.
- **Version:** `Sideload` = `X.Y.Z.BuildNumber`; `Store` = `X.Y.Z.0` (raise `X.Y.Z` for each submission).
- **Signing:** `Sideload` signs binaries, then the package. `Store` leaves the package unsigned (the Store signs it).
- **VC++ runtime:** set `AddVisualC++Runtime: true` for `Sideload` (otherwise the package needs Microsoft's `VCLibs`; warning).
- **Runtime in a package:** the manifest declares `URLSchemes`, `DocumentTypes`, and notification clicks. `Desktop.shared.applicationID` MUST equal the profile's `AppID` (`AppIdentity.appID`). The app folder is read-only; registry settings and `AppData` are private and deleted on uninstall.
- **Tools:** `makeappx`, `makepri`, `signtool` (Windows SDK), ImageMagick 7.

## 7. Linux `LinuxElfFolder.Flatpak`
Output dir receives `<AppID>.yml` (the `flatpak-builder` manifest) and `<AppID>/` (the files it installs), plus the single `.flatpak` with `FileName`.

| Key | Default |
|---|---|
| `FileName` | none (manifest only); must end in `.flatpak` |
| `RuntimeVersion` | `51` (`org.gnome.Platform`, which has GTK 4 and WebKitGTK) |
| `Branch` | `stable` |
| `Permissions` | none: `Network` (external pages, `URLSession`, `LoopbackRedirect`), `StatusItems` (`StatusItem`), `Audio` |
| `FinishArguments` | raw `flatpak build-finish` options, such as `[--filesystem=xdg-download]` |
| `MetaInfo` | AppStream XML file (stores show it; Flathub requires it; warning without it) |

- **Errors:** `Packaging: wrappe` or `system`, `TapeArchive`, an `AppID` with fewer than 3 parts or with `-` before the last part (Flatpak's rule, stricter than SwiftDuet's).
- **Tools (only with `FileName`):** `flatpak`, `flatpak-builder`, `org.gnome.Platform//51` and `org.gnome.Sdk//51` installed from Flathub; `appstreamcli compose` with `MetaInfo`.
- **C library:** the executable is built on the host; if the host's glibc is newer than the runtime's, the manifest's `ldd` check stops `flatpak-builder` → newer `RuntimeVersion`, or an older build host.
- **Sandbox at runtime:** `Desktop.shared.applicationID` MUST equal the profile's `AppID` (`AppIdentity.appID`). Notifications, secrets, printing with the dialog (not `showsDialog(false)`), file dialogs, global hotkeys and opening links use the desktop's portals and need NO permission. Secrets are per-application and don't carry over from outside the Flatpak. Files are only those the user chooses or opens. Data lives in `~/.var/app/<AppID>`.
- **Flathub:** the manifest is a starting point; Flathub expects open-source applications to be built from source.
