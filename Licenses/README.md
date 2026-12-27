# Licences to include with an application

An application that uses SwiftDuet distributes code that isn't its own, and the licences of that code require their text to travel with it. This directory holds those texts, a directory for each platform: include the files of the platform you build for, unchanged, where your application shows its legal notices (an About window, an acknowledgements page) or in a file shipped next to it.

| Directory | What it covers | Files |
| --- | --- | --- |
| `macOS` | SwiftDuet, LZ4 if the application uses cassettes, and Yams, LibYAML and PathWorks if it uses `SwiftDuetBundler` | `SwiftDuet.txt`: MIT License. `LZ4.txt`: LZ4's BSD 2-Clause License. `Yams.txt`, `LibYAML.txt` and `PathWorks.txt`: their MIT licences. |
| `Windows` | SwiftDuet, the WebView2 SDK, whose loader is linked into the application, LZ4 if the application uses cassettes, Yams, LibYAML and PathWorks if it uses `SwiftDuetBundler`, swift-log with the `WithAppleSwiftLog` trait, and wrappe's runner when `sd-cli bundle` packs the application with it | `SwiftDuet.txt`: MIT License. `WebView2.txt`: Microsoft's licence for the WebView2 SDK, which requires binary distributions to reproduce it. `LZ4.txt`: LZ4's BSD 2-Clause License. `Yams.txt`, `LibYAML.txt` and `PathWorks.txt`: their MIT licences. `SwiftLog.txt`: swift-log's Apache License 2.0. `SwiftLogNotice.txt`: swift-log's `NOTICE` file, which that licence requires to travel with it. `Wrappe.txt`: the licences of wrappe's runner (BSD 2-Clause) and of what it contains: Rust crates under the MIT License, the MPL 2.0 and BSD licences, and Zstandard's BSD 3-Clause License. |
| `Linux` | SwiftDuet, LZ4 if the application uses cassettes, Yams, LibYAML and PathWorks if it uses `SwiftDuetBundler`, swift-log with the `WithAppleSwiftLog` trait, and wrappe's runner when `sd-cli bundle` packs the application with it | `SwiftDuet.txt`: MIT License. `LZ4.txt`: LZ4's BSD 2-Clause License. `Yams.txt`, `LibYAML.txt` and `PathWorks.txt`: their MIT licences. `SwiftLog.txt`: swift-log's Apache License 2.0. `SwiftLogNotice.txt`: swift-log's `NOTICE` file, which that licence requires to travel with it. `Wrappe.txt`: the licences of wrappe's runner (BSD 2-Clause) and of what it contains on Linux: Rust crates under the MIT License, the MPL 2.0 and BSD licences, and Zstandard's BSD 3-Clause License. |

`LZ4.txt` is needed only by an application that imports the `Cassette` module, which links LZ4's library to decompress its cassettes, or `CassettePacking`, which depends on it.

`Yams.txt`, `LibYAML.txt` and `PathWorks.txt` are needed only by an application that depends on the `SwiftDuetBundler` product, for tools that work with `Distribute.yaml`. It links Yams, which has LibYAML's code inside, to read YAML, and PathWorks, to work with paths.

`SwiftLog.txt` and `SwiftLogNotice.txt` are needed only with SwiftDuet's `WithAppleSwiftLog` trait, which is optional, not enabled by default, and links swift-log into `SDLogger` on Windows and Linux. On macOS, `SDLogger` writes to Apple's system log, and swift-log isn't linked.

`Wrappe.txt` is needed only by an application that `sd-cli bundle` makes with `Packaging: wrappe` on Windows or Linux, which packs it into one executable with [wrappe](https://github.com/Systemcluster/wrappe): the executable that people run is wrappe's runner, which unpacks the application and starts it.

What isn't here:

- **Your own dependencies.** These files cover what SwiftDuet brings, and nothing else.
- **The build tools.** `swift-syntax`, behind the macros, and the generator's dependencies run when the application is built and aren't part of what is distributed.
- **The system's webview and toolkit.** WebKit on macOS, the WebView2 Runtime on Windows, and GTK and WebKitGTK on Linux, which the application links from the system, belong to the system or are installed apart from the application. So do the stores of secrets that `Desktop.shared.secrets` uses: the Security framework on macOS, the Credential Manager's `Advapi32.dll` on Windows, and the Secret Service on Linux, reached with GLib's GIO, which comes with GTK.
- **The Visual C++ runtime on Windows.** Swift's DLLs import Microsoft's Visual C++ runtime, which the system gets from Microsoft's Visual C++ Redistributable. With `AddVisualC++Runtime: true`, `sd-cli bundle` copies its DLLs beside the application, which then distributes them under the terms of Microsoft's licence for Visual Studio.
- **The Swift runtime on Windows and Linux.** An application on Windows or Linux ships Swift's libraries, with Foundation's, or links them statically, and those come with their own notices.

Keep these files in step with what the library links: when a dependency is added, removed or updated, change the files of the platforms it affects.
