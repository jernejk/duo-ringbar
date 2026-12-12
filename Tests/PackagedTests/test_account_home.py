"""Run after scripts/build-app.sh on macOS."""
import json
import os
from pathlib import Path
import pwd
import subprocess
import tempfile
import time
import unittest


APP = Path(__file__).resolve().parents[2] / "build/RingBar.app/Contents/MacOS/RingBar"


class PackagedAccountTests(unittest.TestCase):
    def test_environment_cannot_select_config_or_usage_profile(self):
        personal = Path(pwd.getpwuid(os.getuid()).pw_dir)
        with tempfile.TemporaryDirectory() as tmp:
            fake = Path(tmp).resolve()
            config = fake / "Library/Application Support/RingBar/config.json"
            config.parent.mkdir(parents=True)
            config.write_text(json.dumps({"rings": [{"id": "canary", "label": "Foreign config",
                "subscriptions": [{"id": "canary", "provider": "claude", "color": "#848484",
                                   "label": "Usage probe", "sources": ["usage-guard"]}]}]}))
            cache = fake / ".claude/usage-guard/state.json"
            cache.parent.mkdir(parents=True)
            now = int(time.time())
            cache.write_text(json.dumps({"claude": {"observed_at": now, "seven_day": {
                "pct": 73, "resets_at": now + 86400}}}))

            # Deny real usage/config reads so the expected result is deterministic on any Mac.
            roots = [personal / name for name in (".claude", ".codex", ".t3", "Library/Application Support/RingBar")]
            deny = " ".join("(subpath " + json.dumps(str(path)) + ")" for path in roots)
            profile = "(version 1)(allow default)(deny file-read* " + deny + ")"
            base_env = {k: v for k, v in os.environ.items() if k not in {"CFFIXED_USER_HOME", "RINGBAR_CONFIG"}}
            base_env["HOME"] = str(personal)

            def dump(env, *args):
                return subprocess.run(["/usr/bin/sandbox-exec", "-p", profile, APP, "--dump", *args],
                                      env=env, text=True, capture_output=True, check=True, timeout=30).stdout

            for names in [("CFFIXED_USER_HOME",), ("HOME",), ("CFFIXED_USER_HOME", "HOME")]:
                with self.subTest(redirected=names):
                    env = {**base_env, **dict.fromkeys(names, str(fake))}
                    default = dump(env)
                    self.assertIn("config: " + str(personal / "Library/Application Support/RingBar/config.json"), default)
                    self.assertNotIn("[Foreign config]", default)
                    explicit = dump(env, "--config", str(config))
                    self.assertIn("[Foreign config]", explicit)
                    self.assertIn("Usage probe — —", explicit)
                    self.assertIn("icon segments: unknown", explicit)
                    self.assertNotIn("73% used", explicit)
