#!/usr/bin/env python3
"""Generates Sources/SwiftDuet/Bridge/BeScript.swift (`enum BeScript`) from be.js alongside this script.

Run after modifying be.js. Usage: Sources/BeScript/Sync.py [--check]
With --check, leaves files untouched and exits non-zero if BeScript.swift is out of date.

Minifies be.js via esbuild (pinned to ESBUILD and fetched via bunx on first run, requiring Bun on PATH). esbuild strips
JSDoc comments and whitespace, simplifies syntax, and mangles local identifiers while preserving top-level bindings and
property names so the `be` API and wire protocol stay intact. The output is embedded as a Swift string literal built
from Python's repr().
"""

import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
SCRIPT = ROOT / "Sources/BeScript/be.js"
OUTPUT = ROOT / "Sources/SwiftDuet/Bridge/BeScript.swift"

# The version of esbuild, fixed so that the same be.js always makes the same BeScript.swift.
ESBUILD = "0.28.2"
# The syntax that the webviews all understand: Safari 15.1 (macOS 12), WebKitGTK 2.40 and WebView2's Chromium.
# ES2022 but for its class static blocks, which Safari has since 16.4.
TARGET = "es2022,safari15.1"

TEMPLATE = '''\
/// `be.js`: JavaScript runtime injected at document start in the main frame of every page.
///
/// Exposes the global `be` object (section 5.8 of the design):
///
/// ```js
/// be.ready                                       // resolves once initial state arrives
/// be.state.count                                 // read-only synced state
/// const stop = be.listen("count", v => …)        // called immediately (if set) and on every change
/// await be.invoke("click", { direction: "up" })  // resolves with return value; rejects with BeError
/// const unanswer = be.answer("canClose", async args => …)  // answers a question from Swift
/// ```
///
/// Also enables window dragging on elements marked with `data-be-drag`, and the drop zones marked with `data-be-drop`.
///
/// Generated from `Sources/BeScript/be.js` by `Sources/BeScript/Sync.py`; edit `be.js` and re-run `Sync.py`.
enum BeScript {
    /// Complete script for a webview whose platform channel snippet declares `postMessage` (sends JSON strings to
    /// Swift), `connect` (registers the receiver called with parsed incoming messages from Swift) and `postFiles`
    /// (sends a `drop` message with the dropped `File` objects on Windows, or `null`).
    static func source(channel: String) -> String {
        "(() => {\\n\\"use strict\\";\\n\\n" + channel + "\\n\\n" + runtime + "\\n})();\\n"
    }

    /// Minified `Sources/BeScript/be.js` runtime (excluding the platform channel snippet).
    private static let runtime = RUNTIME
}
'''

# An escape sequence of Python's repr(), or a double quote, which a repr() in single quotes leaves as it is.
REPR_TOKEN = re.compile(r'\\(x[0-9a-f]{2}|u[0-9a-f]{4}|U[0-9a-f]{8}|.)|"')


def minify(text: str) -> str:
    """Minifies `text` via esbuild and strips any trailing newline.

    Raises RuntimeError (including esbuild's stderr) if Bun is missing from PATH or esbuild fails.
    """
    bunx = shutil.which("bunx")
    if bunx is None:
        raise RuntimeError("bunx, which runs esbuild, isn't on the PATH; install Bun (https://bun.sh)")
    command = [
        bunx, f"esbuild@{ESBUILD}", "--minify", f"--target={TARGET}", "--loader=js", "--charset=utf8",
        "--log-level=warning",
    ]
    result = subprocess.run(command, input=text, capture_output=True, text=True, encoding="utf-8", cwd=ROOT)
    if result.returncode != 0:
        raise RuntimeError(f"esbuild failed:\n{result.stderr.strip()}")
    return result.stdout.rstrip("\n")


def swift_literal(text: str) -> str:
    """Formats `text` as a Swift string literal derived from Python's repr().

    Python and Swift share \\\\, \\', \\n, \\r, and \\t escapes; repr()'s \\xNN, \\uNNNN, and \\UNNNNNNNN escapes are
    rewritten to Swift's \\u{N}, and unescaped double quotes are escaped as \\".
    """
    quoted = repr(text)
    body = quoted[1:-1]

    def convert(match: re.Match) -> str:
        escape = match.group(1)
        if escape is None:
            return '\\"'
        if escape[0] in "xuU" and len(escape) > 1:
            return "\\u{" + escape[1:].lstrip("0").upper().rjust(1, "0") + "}"
        return match.group(0)

    return '"' + REPR_TOKEN.sub(convert, body) + '"'


def main() -> int:
    """Regenerates BeScript.swift, or (with --check) verifies it matches be.js."""
    arguments = sys.argv[1:]
    if arguments not in ([], ["--check"]):
        print("usage: Sources/BeScript/Sync.py [--check]", file=sys.stderr)
        return 1

    try:
        runtime = minify(SCRIPT.read_text(encoding="utf-8"))
    except RuntimeError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    swift = TEMPLATE.replace("RUNTIME", swift_literal(runtime))

    if arguments == ["--check"]:
        if not OUTPUT.exists() or OUTPUT.read_text(encoding="utf-8") != swift:
            relative = OUTPUT.relative_to(ROOT)
            print(f"error: {relative} isn't what be.js makes; run Sources/BeScript/Sync.py.", file=sys.stderr)
            return 1
        return 0

    OUTPUT.write_text(swift, encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
