import Testing

/// The tests that run one at a time, because they share the screen and the webview's processes: those of every
/// platform, and those of Windows and Linux. macOS's suites run beside them, each one test at a time.
@MainActor
@Suite(.serialized)
enum ScreenTests {
}
