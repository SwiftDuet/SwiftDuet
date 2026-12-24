# sd-cli bundle — Microsoft compliance

This annex to the [user manual of sd-cli bundle](BundlerManual.md) is about what Windows requires of an application before it trusts it, and the keys of `WindowsExeFolder` with which `sd-cli bundle` meets it: the Authenticode signature of the executable and the DLLs, and the MSIX package in which it reaches the Microsoft Store, or people who download it. The other keys of `WindowsExeFolder`, the icon, the version information, the manifest, `Packaging` and the zip, are in section 4.5 of the manual.

## 1. `Signature`

`Signature`, in `WindowsExeFolder`, gives the executable and the DLLs an Authenticode signature, with the Windows SDK's `signtool`, so that Windows and antiviruses know who made them: SmartScreen warns about an unsigned executable downloaded from the internet, and Smart App Control blocks it. It names one certificate, with one of `Thumbprint`, `Subject`, `File` and `ArtifactSigning`:

| Key | Default | Meaning |
|---|---|---|
| `Thumbprint` | | The SHA-1 thumbprint of a certificate in a store, 40 hexadecimal digits, as `Get-ChildItem Cert:\CurrentUser\My` lists them; spaces, and the invisible mark that the certificate's dialog copies with it, are left out. |
| `Subject` | | The name of the subject of a certificate in a store, or part of it, such as `Example Ltd`. |
| `MachineStore` | `false` | With `Thumbprint` or `Subject`, whether the certificate is in the machine's store instead of the user's. |
| `File` | | A PFX file, with the certificate and its private key. |
| `Password` | | With `File`, the PFX's password, which sd-cli bundle hides in its messages. Take it from an environment variable, with `($VAR)` (section 5 of the manual), so that it isn't in the configuration file. |
| `ArtifactSigning` | | Microsoft's Artifact Signing, formerly Trusted Signing: `Metadata`, the JSON file with the account's `Endpoint`, `CodeSigningAccountName` and `CertificateProfileName`, and `Dlib`, the path of `Azure.CodeSigning.Dlib.dll`, from the `Microsoft.ArtifactSigning.Client` package, for the architecture of `signtool`. |
| `Timestamp` | `true` | Whether a timestamp server countersigns the signature, so that it stays valid after the certificate expires. `ArtifactSigning` needs one, because its certificates last three days. |
| `TimestampServer` | DigiCert's, `http://timestamp.digicert.com`; with `ArtifactSigning`, Microsoft's, `http://timestamp.acs.microsoft.com` | The URL of the RFC 3161 timestamp server, such as the one of the authority that issued the certificate. |

```yaml
"Release: Windows":
  WindowsExeFolder:
    Signature:
      Thumbprint: 1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b
```

```yaml
"Release: Windows":
  WindowsExeFolder:
    Signature:
      File: Signing/Example.pfx
      Password: ($EXAMPLE_PFX_PASSWORD)
```

```yaml
"Release: Windows":
  WindowsExeFolder:
    Signature:
      ArtifactSigning:
        Metadata: Signing/metadata.json
        Dlib: C:/Tools/ArtifactSigning/bin/x64/Azure.CodeSigning.Dlib.dll
```

sd-cli bundle signs with SHA-256, `signtool sign /fd SHA256`, timestamped with `/tr` and `/td SHA256`, after it gives the executable its identity, which changes the file. It signs, in one call, the executable and the DLLs of the folder that have no signature yet: the build's, and Swift's unless they come signed; those that have one, such as the Visual C++ runtime's, which Microsoft signs, keep it. With `Packaging: wrappe`, it signs them before wrappe packs them, because they run from where wrappe unpacks them, and then signs the packed executable; wrappe's runner still finds what it packed after the signature. A warning of `signtool`'s stops sd-cli bundle, as an error does. Artifact Signing needs `signtool` 10.0.22621.755 or later, though not that of the Windows SDK 10.0.20348, and the .NET 8 Runtime.

## 2. `MSIX`

`MSIX`, in `WindowsExeFolder`, puts the folder in an MSIX package, which Windows installs, updates and uninstalls by itself. The output directory gets only the package. Its extension says which kind it is: an `.msix` is for one architecture, and an `.msixbundle` holds a package for each of `Architectures`, from which each PC installs its own.

| Key | Default | Meaning |
|---|---|---|
| `FileName` | required | The package's name in the output directory, such as `Example.msixbundle` or `Example.msix`. |
| `Distribution` | `Sideload` | How the package reaches people: `Sideload`, from anywhere but the Store, or `Store`, on the Microsoft Store. |
| `Publisher` | required | The publisher's distinguished name. With `Sideload`, exactly the subject of the certificate of `Signature`, as `Get-ChildItem Cert:\CurrentUser\My` shows it; with `Store`, the one that Partner Center gives, in the product's identity, such as `CN=01234567-89AB-CDEF-0123-456789ABCDEF`. |
| `PublisherDisplayName` | `CompanyName` | The publisher's name as people see it. Required without `CompanyName`. With `Store`, the one of the account. |
| `IdentityName` | `AppID` | The package's name, which identifies it together with `Publisher`: 3 to 50 ASCII letters, digits, `.` and `-`. With `Store`, the one that Partner Center gives. |
| `Description` | `FileDescription`, or `Name` | The application's description. |
| `MinimumSystemVersion` | `10.0.19041.0` | The oldest version of Windows on which it can be installed. `10.0.19041.0`, Windows 10, version 2004, is the lowest it can have. |

```yaml
"Release: Windows":
  WindowsExeFolder:
    Architectures: [x86_64, arm64]
    AddVisualC++Runtime: true
    Signature:
      Subject: Example Ltd
    MSIX:
      FileName: Example.msixbundle
      Publisher: CN=Example Ltd, C=PT
      PublisherDisplayName: Example Ltd
```

```yaml
"Store: Windows":
  WindowsExeFolder:
    Architectures: [x86_64, arm64]
    MSIX:
      FileName: Example.msixbundle
      Distribution: Store
      Publisher: CN=01234567-89AB-CDEF-0123-456789ABCDEF
      PublisherDisplayName: Example Ltd
      IdentityName: 12345Example.Example
```

The package needs the profile's `Icon`, from which sd-cli bundle makes its images: the icon in the sizes of the Start menu, the taskbar and the Store, and those of `DocumentTypes`. It can't go with `ZipArchive`, nor with `Packaging: wrappe`, whose executable unpacks itself outside the package.

**`Sideload`** needs `Signature`, because Windows installs only a signed package. sd-cli bundle signs the executable and the DLLs, and then the package, with the same certificate, which each PC must trust: one from an authority that Windows trusts, or Artifact Signing's. The version is the four numbers of the executable's: the version's `X.Y.Z` and `BuildNumber`, or 0. Windows updates an installed package only to a higher one.

**`Store`** leaves the package unsigned, because the Store signs it, under its own certificate, once it's approved; with `Signature`, the executable and the DLLs inside are signed. The version is `X.Y.Z.0`, since the Store keeps the last number for itself, so two submissions can't differ only in `BuildNumber`, and `X` can't be 0. The application runs with the user's rights, as outside a package, with the capability `runFullTrust`, about which Partner Center asks why it needs it.

The Visual C++ runtime comes in the folder with `AddVisualC++Runtime: true`. Without it, the package depends on Microsoft's `VCLibs` package, which the Store installs too. Windows doesn't when it installs a package from elsewhere, so sd-cli bundle warns about it with `Sideload`.

### 2.1 What changes for the application

An application in a package runs the same code, with these differences:

- Its folder can't be written, in `C:\Program Files\WindowsApps`.
- What it writes in the registry, such as the settings of `UserSettings`, and in the user's `AppData`, such as WebView2's data, is private to it, and Windows deletes it when the application is uninstalled. An application that people had from a zip starts from new settings in the package.
- The package's manifest declares `URLSchemes`, `DocumentTypes` and what the clicks on the notifications start, instead of SwiftDuet as it runs. `Desktop.shared.applicationID` must be the profile's `AppID`, as `AppIdentity.appID` gives it (section 8 of the manual), or the clicks don't reach the application.

To try a package on a PC without buying a certificate, make one with PowerShell's `New-SelfSignedCertificate -Type CodeSigningCert -Subject "CN=Example Ltd, C=PT" -CertStoreLocation Cert:\CurrentUser\My`, give its `Thumbprint` to `Signature`, and import it, without its private key, into the machine's `TrustedPeople` store. That PC then trusts whatever the certificate signs: remove it from both stores afterwards.

## 3. The tools

Besides those that section 10 of the manual lists, sd-cli bundle needs these on Windows, and checks for them before building:

| Tool | When | Where it comes from |
|---|---|---|
| `signtool` | `WindowsExeFolder` with `Signature` | The Windows SDK, which Swift needs: on the `PATH`, as in a Developer Command Prompt, or else the newest version under the registry's `KitsRoot10`. |
| `makeappx`, `makepri` | `WindowsExeFolder` with `MSIX`, to make the packages and to index their images | The Windows SDK, found in the same way. |
| `magick` | `WindowsExeFolder` with `MSIX`, to make the package's images | ImageMagick 7: `winget install ImageMagick.ImageMagick`. |

## 4. Errors

| Error | What to do |
|---|---|
| `… Signature needs one certificate` | Give one of `Thumbprint`, `Subject`, `File` and `ArtifactSigning` (section 1). |
| `… MachineStore goes only with Thumbprint or Subject`, `… Password goes only with File, a PFX`, `… TimestampServer can't go with Timestamp: false` | Remove the key, which the certificate you chose doesn't use. |
| `… Thumbprint must be the certificate's SHA-1 thumbprint` | Copy the 40 hexadecimal digits of the certificate's thumbprint, as `Get-ChildItem Cert:\CurrentUser\My` lists them. |
| `… needs a timestamp with ArtifactSigning` | Remove `Timestamp: false`: Artifact Signing's certificates last three days. |
| `… Password is empty` | Give it the PFX's password, or remove it if the PFX has none. With `($VAR)`, the variable is set, but empty. |
| `signtool sign … failed` | `signtool` says why: often a certificate that isn't in the store, or a wrong password; with Artifact Signing, an `Endpoint` of another region than the account's, which gives `403 Forbidden`. |
| `signtool sign … failed`, with `… its subject may not be MSIX.Publisher` | Give `Publisher` exactly the subject of the certificate, with its attributes in the same order. |
| `… MSIX.FileName is …, which must end in .msix … or .msixbundle` | Give the package one of the two extensions (section 2). |
| `… an .msix holds a single architecture` | Name an `.msixbundle`, or leave one architecture in `Architectures`. |
| `… has MSIX and Packaging: wrappe`, `… has MSIX and Packaging: static in a debug build`, `… has MSIX and ZipArchive` | Use `Packaging: copy`, or `static` in a release build, and remove `ZipArchive`. |
| `… MSIX needs Signature` | Add `Signature`, or `Distribution: Store` if the package is for the Store. |
| `… MSIX needs the profile's Icon` | Add `Icon`, a PNG. `Ico` isn't enough. |
| `… MSIX.IdentityName, by default AppID, is …, which can't identify an MSIX package` | Give `IdentityName` a name with the characters that a package allows. |
| `… MSIX.Publisher is "…", which isn't a distinguished name` | Begin it with an attribute, usually `CN=`. |
| `… MSIX.MinimumSystemVersion is …, but the package needs 10.0.19041.0` | Give a later version, or remove the key. |
| `the version is …, but the Store takes none that begins with 0` | Give `Version` a first number of 1 or more. |
| `makeappx pack … failed` | `makeappx` says why, such as a value that the manifest can't have, with its line. |
| `… needs Microsoft's VCLibs package …` (a warning) | Set `AddVisualC++Runtime: true`, or ship the `VCLibs` package too. |
