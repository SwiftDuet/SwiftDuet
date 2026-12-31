# ``SwiftDuetBundler``

@Metadata {
    @PageImage(purpose: icon, source: "SwiftDuetBundler-card", alt: "A window going into an open box")
    @PageImage(purpose: card, source: "SwiftDuetBundler-card", alt: "A window going into an open box")
}

Read, check and run the profiles of `Distribute.yaml`, as `sd-cli bundle` does.

## Overview

`sd-cli bundle` turns a package into something to distribute, as a profile of `Distribute.yaml` says. This module is what it's made of, for tools of your own that work with that file, such as an editor. An application doesn't need it to be distributed with `sd-cli bundle`.

A ``ProfileDocument`` has the profiles of a configuration file as they're written. From it, you can take the values of a profile with those of its parents, or check it, without building anything:

```swift
import SwiftDuetBundler

let document = try ProfileDocument(ConfigMapping.parsing(yaml: text, file: "Distribute.yaml"))
let values = try document.resolve("Mac")
let report = document.check(
    "Mac",
    configurationDirectory: "/Projects/UUIDBar",
    git: Git(directory: "/Projects/UUIDBar")
)
for error in report.errors {
    print(error.message)    // Mac.Icon names /Projects/UUIDBar/Icon.png, which doesn't exist
}
```

The errors and the warnings are those that `sd-cli bundle` prints. A profile can be checked on any platform, although only its own can make its distributable.

``Schema`` has every key that a profile can have, with the type of its value.

> Note: The keys and what they mean are in the [Distribute.yaml reference](https://swiftduet.github.io/CLI-Tools/distribute-yaml/) and the [sd-cli bundle documentation](https://swiftduet.github.io/CLI-Tools/bundle/).

## Topics

### Reading profiles

- ``ProfileDocument``
- ``ProfileKey``
- ``ConfigMapping``
- ``ConfigValue``
- ``ConfigScalar``

### Checking profiles

- ``ProfileDocument/check(_:configurationDirectory:git:environment:)``
- ``ProfileReport``
- ``GitRepository``
- ``Git``
- ``NoGitRepository``
- ``BundlerError``

### The keys

- ``Schema``
- ``SchemaField``
- ``SchemaType``

### A profile's options

- ``Profile``
- ``FormatKey``
- ``MacOSAppBundleOptions``
- ``WindowsExeFolderOptions``
- ``LinuxElfFolderOptions``

### Making distributables

- ``Bundler``
- ``BundlerMessage``
