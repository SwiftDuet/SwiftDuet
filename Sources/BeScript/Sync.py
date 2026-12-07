#!/usr/bin/env python3
"""Makes Sources/SwiftDuet/Bridge/BeScript.swift, the enum BeScript, from be.js, beside this script.

Run it after changing be.js. Usage: Sources/BeScript/Sync.py [--check]
With --check, changes nothing, and fails if BeScript.swift isn't what be.js makes.

The comment lines at the start of be.js, up to the first line that isn't one, aren't part of the script. The rest
becomes a Swift string literal, made from Python's repr() of the text.
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
SCRIPT = ROOT / "Sources/BeScript/be.js"
OUTPUT = ROOT / "Sources/SwiftDuet/Bridge/BeScript.swift"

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

    /// Everything but the channel: `Sources/BeScript/be.js`.
    private static let runtime = RUNTIME
}
'''

# An escape sequence of Python's repr(), or a double quote, which a repr() in single quotes leaves as it is.
REPR_TOKEN = re.compile(r'\\(x[0-9a-f]{2}|u[0-9a-f]{4}|U[0-9a-f]{8}|.)|"')


def runtime(text: str) -> str:
    """The script, without its leading comment and the blank lines after it."""
    lines = text.splitlines(keepends=True)
    start = 0
    while start < len(lines) and (lines[start].startswith("//") or not lines[start].strip()):
        start += 1
    return "".join(lines[start:]).rstrip("\n")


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

    swift = TEMPLATE.replace("RUNTIME", swift_literal(runtime(SCRIPT.read_text(encoding="utf-8"))))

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
