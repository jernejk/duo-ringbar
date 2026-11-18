#!/usr/bin/env python3
"""Opt-in tee for Claude Code's statusline. RingBar never runs this itself.

Claude Code passes a JSON payload on stdin each time it draws the statusline.
This writes only the weekly allowance to ~/.claude/ringbar-statusline.json.
The rest of the payload, including any conversation text, is discarded.

Add it at the top of ~/.claude/statusline-command.sh, ahead of whatever that
script already prints:

    payload=$(cat)
    printf '%s' "$payload" | /path/to/RingBar/scripts/statusline-tee.py
    printf '%s' "$payload" | /path/to/the-existing-statusline

Failure exits 0, so a broken tee cannot break the statusline. The script
refuses to follow ~/.claude if it points at a client account.
"""

from __future__ import annotations

import json
import os
import sys
import time


def main() -> int:
    try:
        write(sys.stdin.read())
    except Exception:
        pass
    return 0


def write(raw: str) -> None:
    payload = json.loads(raw)
    week = (payload.get("rate_limits") or {}).get("seven_day") or {}
    used = week.get("used_percentage")
    resets = week.get("resets_at")
    if isinstance(used, bool) or not isinstance(used, (int, float)):
        return
    root = personal_claude()
    if root is None:
        return
    body = {
        "observed_at": time.time(),
        "used_percent": used,
        "resets_at": resets,
    }
    dest = os.path.join(root, "ringbar-statusline.json")
    tmp = dest + ".tmp"
    if os.path.islink(tmp):
        os.unlink(tmp)
    data = (json.dumps(body, separators=(",", ":")) + "\n").encode()
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    fd = os.open(tmp, flags, 0o600)
    try:
        os.write(fd, data)
        os.fsync(fd)
    finally:
        os.close(fd)
    os.chmod(tmp, 0o600)
    os.replace(tmp, dest)


def personal_claude() -> str | None:
    root = os.path.realpath(os.path.expanduser("~/.claude"))
    if os.path.basename(root) != ".claude" or not os.path.isdir(root):
        return None
    parts = root.split(os.sep)
    if any(part.startswith(".claude-asf") or part.startswith(".codex-client") for part in parts):
        return None
    return root


if __name__ == "__main__":
    sys.exit(main())
