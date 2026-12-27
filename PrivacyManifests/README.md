# Privacy manifests of SwiftDuet's modules

Apple asks every app that calls one of its [required-reason APIs](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api) to say why, in a privacy manifest, `PrivacyInfo.xcprivacy`. SwiftDuet calls some of them on your application's behalf, so a manifest for your application must declare SwiftDuet's reasons as well as yours. This directory holds those declarations, one manifest for each module that has any. `sd-cli bundle` merges the ones for the modules your application links into the manifest it writes in `Contents/Resources/PrivacyInfo.xcprivacy`, with your own, from the profile's `PrivacyManifest`. Without `sd-cli bundle`, merge them into your manifest yourself.

| File | Module, and the products that link it | API category | Reason | Where, and why |
| --- | --- | --- | --- | --- |
| `SwiftDuet.xcprivacy` | `SwiftDuet`, which `Cassette` and `CassettePacking` link too | `UserDefaults` | `CA92.1` | `Desktop.shared.userSettings` keeps the application's settings in its own `UserDefaults` domain or suite (`Platforms/AppKit/UserDefaultsStore.swift`). |
| | | `SystemBootTime` | `35F9.1` | `ProcessInfo.systemUptime` measures the time between events within the application: how often a window has reloaded its page after its web process ended (`Application/Window.swift`), and how long ago a status item's window closed (`Platforms/AppKit/NativeStatusItem.swift`). |
| `LoopbackRedirect.xcprivacy` | `LoopbackRedirect` | `SystemBootTime` | `35F9.1` | `ProcessInfo.systemUptime` measures how long the listener has waited for the browser's redirect (`LoopbackRedirectListener.swift`). |

The other modules, `Cassette` and `CassettePacking` themselves, `CassetteFormat`, `CassetteWriting`, `CassetteRegistry`, `MIMETypes` and `SwiftDuetBundler`, call none of these APIs. Nor does any module collect data or track, so the manifests declare neither.

SwiftDuet reads no setting of the system's through `UserDefaults`: `CA92.1` covers only the application's own information, and Apple lists no reason for the system's. So a double click on a drag region zooms the window, rather than doing what the user chose in System Settings for title bars, `AppleActionOnDoubleClick`, which only `UserDefaults` reads.

Only what reaches the application counts: `sd-cli`, the macros and the generator run when the application is built, and aren't in it.

Keep these files in step with the code: when a module that reaches applications starts or stops calling a required-reason API, change its manifest and this table. A new module with a manifest needs an entry in `PrivacyManifest.swiftDuetModules`, in `Sources/SwiftDuetBundler/Package/PrivacyManifest.swift`, with the products that link it.
