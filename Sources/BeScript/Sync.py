#!/usr/bin/env python3
"""Makes Sources/SwiftDuet/Bridge/BeScript.swift, the enum BeScript, from be.js, beside this script.

Run it after changing be.js. Usage: Sources/BeScript/Sync.py [--check]
With --check, changes nothing, and fails if BeScript.swift isn't what be.js makes.

be.js is minified by esbuild, of the version ESBUILD, which bunx fetches the first time, so Bun must be on the PATH.
esbuild transforms the text without bundling it: it removes the comments, which document be.js with JSDoc, and the
whitespace, simplifies the syntax and shortens the names of local variables and parameters, but keeps the names at
the top level of the script and every property's, so the `be` object and its messages are the same. The result
becomes a Swift string literal, made from Python's repr() of the text.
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
# The syntax that the webviews all understand: Safari 16.1 (macOS 13), WebKitGTK 2.40 and WebView2's Chromium.
# ES2022 but for its class static blocks, which Safari has since 16.4.
TARGET = "es2022,safari16.1"

TEMPLATE = '''\
/// `be.js`: the JavaScript runtime injected at the start of every page, in the main frame only.
///
/// It creates the global `be` object (section 5.8 of the design):
///
/// ```js
/// be.ready                                       // resolved when the initial state arrives
/// be.state.count                                 // read-only
/// const stop = be.listen("count", v => …)        // called right away (if there is a value) and on every change
/// await be.invoke("click", { direction: "up" })  // resolves with the returned value; rejects with BeError
/// const unanswer = be.answer("canClose", async args => …)  // answers a question from Swift
/// ```
///
/// It also makes the elements marked with `data-be-drag` move the window when pressed, as a title bar does.
///
/// This file is made from `Sources/BeScript/be.js` by `Sources/BeScript/Sync.py`: change `be.js`, and run `Sync.py`.
enum BeScript {
    /// The script, for a webview whose message channel is made by `channel`: JavaScript that declares `postMessage`,
    /// which sends JSON text to Swift, and `connect`, which is given the function that receives Swift's messages, as
    /// objects.
    static func source(channel: String) -> String {
        "(() => {\\n\\"use strict\\";\\n\\n" + channel + "\\n\\n" + runtime + "\\n})();\\n"
    }

    /// Everything but the channel: `Sources/BeScript/be.js`, minified.
    private static let runtime = RUNTIME
}
'''

# An escape sequence of Python's repr(), or a double quote, which a repr() in single quotes leaves as it is.
REPR_TOKEN = re.compile(r'\\(x[0-9a-f]{2}|u[0-9a-f]{4}|U[0-9a-f]{8}|.)|"')


def minify(text: str) -> str:
    """The JavaScript `text`, minified by esbuild, without a line break at the end.

    Raises RuntimeError if Bun isn't on the PATH or esbuild fails, with esbuild's messages.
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
    """A Swift string literal of `text`, made from its repr().

    Python and Swift share the escapes \\\\, \\', \\n, \\r and \\t; repr()'s \\xNN, \\uNNNN and \\UNNNNNNNN become
    Swift's \\u{N}, and a double quote, which repr() doesn't escape when it quotes with single quotes, becomes \\".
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
    """Writes BeScript.swift, or, with --check, compares it with what it would write."""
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
