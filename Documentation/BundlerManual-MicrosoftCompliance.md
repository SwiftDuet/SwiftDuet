# sd-cli bundle — Microsoft compliance

This annex to the [user manual of sd-cli bundle](BundlerManual.md) is about what Windows requires of an application before it trusts it, and the keys of `WindowsExeFolder` with which `sd-cli bundle` meets it: the Authenticode signature of the executable and the DLLs. The other keys of `WindowsExeFolder`, the icon, the version information, the manifest, `Packaging` and the zip, are in section 4.5 of the manual.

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

## 2. The tools

Besides those that section 10 of the manual lists, sd-cli bundle needs this one on Windows, and checks for it before building:

| Tool | When | Where it comes from |
|---|---|---|
| `signtool` | `WindowsExeFolder` with `Signature` | The Windows SDK, which Swift needs: on the `PATH`, as in a Developer Command Prompt, or else the newest version under the registry's `KitsRoot10`. |

## 3. Errors

| Error | What to do |
|---|---|
| `… Signature needs one certificate` | Give one of `Thumbprint`, `Subject`, `File` and `ArtifactSigning` (section 1). |
| `… MachineStore goes only with Thumbprint or Subject`, `… Password goes only with File, a PFX`, `… TimestampServer can't go with Timestamp: false` | Remove the key, which the certificate you chose doesn't use. |
| `… Thumbprint must be the certificate's SHA-1 thumbprint` | Copy the 40 hexadecimal digits of the certificate's thumbprint, as `Get-ChildItem Cert:\CurrentUser\My` lists them. |
| `… needs a timestamp with ArtifactSigning` | Remove `Timestamp: false`: Artifact Signing's certificates last three days. |
| `… Password is empty` | Give it the PFX's password, or remove it if the PFX has none. With `($VAR)`, the variable is set, but empty. |
| `signtool sign … failed` | `signtool` says why: often a certificate that isn't in the store, or a wrong password; with Artifact Signing, an `Endpoint` of another region than the account's, which gives `403 Forbidden`. |
