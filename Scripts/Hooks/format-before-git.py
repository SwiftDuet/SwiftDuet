#!/usr/bin/env python3
"""PreToolUse hook (Claude Code & Antigravity): format dirty Swift files before git commands.

Invoked by both .claude/settings.json and .agents/hooks.json so both agents share one script.
"""

import json
import os
import re
import subprocess
import sys

REPO_ROOT = os.path.realpath(os.path.join(os.path.dirname(__file__), "..", ".."))
GIT_COMMAND = re.compile(r"(?:^|[;&|(\n]\s*)(?:\w+=\S+\s+)*(?:command\s+|env\s+)?(?:/\S*/)?git(?:\s|$)")


def extract_command(payload: dict) -> tuple[str, bool]:
    """Return (command_line, is_antigravity)."""
    if "toolCall" in payload:
        args = (payload.get("toolCall") or {}).get("args") or {}
        return args.get("CommandLine") or "", True
    tool_input = payload.get("tool_input") or {}
    return tool_input.get("command") or "", False


def main() -> None:
    try:
        payload = json.load(sys.stdin)
    except Exception:
        print("{}")
        return

    command, is_antigravity = extract_command(payload)

    if GIT_COMMAND.search(command):
        try:
            dirty = subprocess.run(
                ["git", "status", "--porcelain", "--", "*.swift"],
                cwd=REPO_ROOT,
                capture_output=True,
                text=True,
                timeout=10,
            )
            if dirty.returncode == 0 and dirty.stdout.strip():
                subprocess.run(
                    [os.path.join(REPO_ROOT, "Scripts", "Format.sh")],
                    cwd=REPO_ROOT,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=55,
                )
        except Exception:
            pass

    if is_antigravity:
        print("{}")


if __name__ == "__main__":
    main()
