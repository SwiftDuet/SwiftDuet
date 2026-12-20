# ``SwiftDuetTesting``

@Metadata {
    @PageImage(purpose: icon, source: "SwiftDuetTesting-card", alt: "A web page window drawn in dashes, with a tick")
    @PageImage(purpose: card, source: "SwiftDuetTesting-card", alt: "A web page window drawn in dashes, with a tick")
}

Test a window's `@Tell` state, `@Invocable` methods and `@Ask` questions with `swift test`, without a screen or a webview.

## Overview

A ``TestPage`` stands in for a window's real web page. It connects to an unattached window and speaks the same JSON bridge protocol as `be.js`, so your tests exercise the same serialisation, error handling and message ordering that a real frontend sees.

Each window's `@Tell` properties, `@Invocable` methods and `@Ask` questions are exposed on ``TestPage`` using their Swift names, parameter labels and types:

```swift
import SwiftDuetTesting
import Testing
@testable import VendingMachineApp

@MainActor @Test func aReceiptIsPrintedWhenTheCustomerWantsOne() async throws {
    let page = try TestPage(for: VendingMachine())
    page.answer.wantsReceipt { _ in true }

    try page.invoke.insert(coin: 200)
    try page.invoke.buy(.cola)

    #expect(try page.state.credit == 50)
    try await page.wait { try $0.receipts == 1 }
}
```

### Setting up a test target

Add `SwiftDuetTesting` as a dependency and `SwiftDuetTestPagePlugin` as a build-tool plugin on your test target. The plugin scans `@Exposed` windows in the test target and its local package dependencies, then generates the typed `TestPage` extensions directly into the test target:

```swift
.testTarget(
    name: "VendingMachineAppTests",
    dependencies: [
        "VendingMachineApp",
        .product(name: "SwiftDuetTesting", package: "SwiftDuet"),
    ],
    plugins: [.plugin(name: "SwiftDuetTestPagePlugin", package: "SwiftDuet")]
)
```

### What you can test

- **State (`page.state`, `page.history`)**: Read the latest value of each `@Tell` property, or inspect every value the page received in order.
- **Invocations (`page.invoke`)**: Call `@Invocable` methods synchronously and assert on return values or thrown ``BeError`` values.
- **Questions (`page.answer`, `page.question`)**: Register handlers to answer `@Ask` questions automatically, or hold individual questions as a ``TestQuestion`` to inspect arguments, delay answers, inject errors, or trigger timeouts immediately.
- **Page lifecycle**: Simulate reloads (``TestPage/reload(sourceLocation:)``), failed navigations (``TestPage/failNavigation(sourceLocation:)``) and window disconnection (``TestPage/disconnect()``), and inspect raw JSON traffic with ``TestPage/messages``.

> Note: `SwiftDuetTesting` and its hooks inside `SwiftDuet` are compiled only in debug builds (the default for `swift test`), so no test support code is included in release builds of your application.

## Topics

### Essentials

- ``TestPage``
- ``TestQuestion``

### Errors

- ``BeError``
- ``TestPageError``
