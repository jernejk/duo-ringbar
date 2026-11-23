import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[2] / "scripts/statusline-tee.py"


class StatuslineTests(unittest.TestCase):
    def test_only_personal_in_range_updates_replace_the_cache(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / ".claude"
            root.mkdir()
            dest = root / "ringbar-statusline.json"

            def run(used, config_dir):
                payload = {"rate_limits": {"seven_day": {"used_percentage": used, "resets_at": 1800000000}}}
                subprocess.run([SCRIPT], input=json.dumps(payload), text=True, check=True,
                               env={**os.environ, "HOME": tmp, "CLAUDE_CONFIG_DIR": str(config_dir)})

            run(0, root)
            self.assertEqual(json.loads(dest.read_text())["used_percent"], 0)
            run(100, root)
            good = dest.read_bytes()
            self.assertEqual(json.loads(good)["used_percent"], 100)
            self.assertEqual(dest.stat().st_mode & 0o777, 0o600)
            for used, path in [(101, root), (-1, root), (False, root), (50, Path(tmp) / ".claude-asf")]:
                run(used, path)
                self.assertEqual(dest.read_bytes(), good)
