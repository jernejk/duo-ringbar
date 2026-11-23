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
import tempfile
import time


def main() -> int:
    try:
        root = personal_claude()
        if root is not None:
            write(sys.stdin.read(), root)
    except Exception:
        pass
    return 0


def write(raw: str, root: str) -> None:
    payload = json.loads(raw)
    week = (payload.get("rate_limits") or {}).get("seven_day") or {}
    used = week.get("used_percentage")
    resets = week.get("resets_at")
    if isinstance(used, bool) or not isinstance(used, (int, float)):
        return
    if not 0 <= used <= 100:
        return
    body = {
        "observed_at": time.time(),
        "used_percent": used,
        "resets_at": resets,
    }
    dest = os.path.join(root, "ringbar-statusline.json")
    with tempfile.NamedTemporaryFile(mode="w", dir=root, delete=False) as tmp:
        try:
            json.dump(body, tmp, separators=(",", ":"), allow_nan=False)
            tmp.write("\n")
            tmp.flush()
            os.fsync(tmp.fileno())
            os.replace(tmp.name, dest)
        finally:
            if os.path.exists(tmp.name):
                os.unlink(tmp.name)


def personal_claude() -> str | None:
    root = os.path.realpath(os.path.expanduser("~/.claude"))
    configured = os.path.expanduser(os.environ.get("CLAUDE_CONFIG_DIR") or "~/.claude")
    if any(p.lower().startswith((".claude-asf", ".codex-client")) for p in configured.split(os.sep)):
        return None
    if os.path.realpath(configured) != root:
        return None
    if os.path.basename(root) != ".claude" or not os.path.isdir(root):
        return None
    parts = root.split(os.sep)
    if any(part.lower().startswith((".claude-asf", ".codex-client")) for part in parts):
        return None
    return root


if __name__ == "__main__":
    sys.exit(main())
