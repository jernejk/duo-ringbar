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

from datetime import datetime
import json
import math
import os
import pwd
import sys
import time
import uuid


def main() -> int:
    try:
        root = personal_claude()
        if root is not None:
            fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            try:
                write(sys.stdin.read(), fd)
            finally:
                os.close(fd)
    except Exception:
        pass
    return 0


def write(raw: str, directory: int) -> None:
    payload = json.loads(raw)
    week = (payload.get("rate_limits") or {}).get("seven_day") or {}
    used = week.get("used_percentage")
    resets = week.get("resets_at")
    if isinstance(used, bool) or not isinstance(used, (int, float)):
        return
    if not 0 <= used <= 100:
        return
    if isinstance(resets, str):
        try:
            reset = datetime.fromisoformat(resets.replace("Z", "+00:00"))
            resets = reset.timestamp() if reset.tzinfo else None
        except ValueError:
            resets = None
    if type(resets) not in (int, float) or not math.isfinite(resets) or resets <= 0:
        resets = None
    body = {
        "observed_at": time.time(),
        "used_percent": used,
        "resets_at": resets,
    }
    dest = "ringbar-statusline.json"
    tmp = f".ringbar-{uuid.uuid4().hex}.tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=directory)
    try:
        with os.fdopen(fd, "w") as stream:
            json.dump(body, stream, separators=(",", ":"), allow_nan=False)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(tmp, dest, src_dir_fd=directory, dst_dir_fd=directory)
    finally:
        try:
            os.unlink(tmp, dir_fd=directory)
        except FileNotFoundError:
            pass


def personal_claude() -> str | None:
    home = os.path.realpath(pwd.getpwuid(os.getuid()).pw_dir)
    declared_home = os.path.expanduser("~")
    if os.path.realpath(declared_home) != home:
        return None
    root = os.path.join(home, ".claude")
    configured = os.path.expanduser(os.environ.get("CLAUDE_CONFIG_DIR") or "~/.claude")
    if any(part.lower().startswith((".claude-", ".codex-client")) and part.lower() != ".claude-plugin"
           for path in (declared_home, configured, root) for part in path.split(os.sep)):
        return None
    if os.path.realpath(configured) != root:
        return None
    if os.path.islink(root) or not os.path.isdir(root):
        return None
    return root


if __name__ == "__main__":
    sys.exit(main())
