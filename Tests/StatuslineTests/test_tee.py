from importlib.util import module_from_spec, spec_from_file_location
from io import StringIO
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[2] / "scripts/statusline-tee.py"


spec = spec_from_file_location("ringbar_statusline", SCRIPT)
tee = module_from_spec(spec)
spec.loader.exec_module(tee)


def feed(home, config_dir, used, reset=1800000000):
    payload = {"rate_limits": {"seven_day": {"used_percentage": used, "resets_at": reset}}}
    with patch.dict(os.environ, {"HOME": str(home), "CLAUDE_CONFIG_DIR": str(config_dir)}), \
         patch.object(tee.pwd, "getpwuid", return_value=SimpleNamespace(pw_dir=str(home))), \
         patch.object(tee.sys, "stdin", StringIO(json.dumps(payload))):
        return tee.main()


class StatuslineTests(unittest.TestCase):
    def test_only_personal_in_range_updates_replace_the_cache(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / ".claude"
            root.mkdir()
            dest = root / "ringbar-statusline.json"

            feed(tmp, root, 0)
            self.assertEqual(json.loads(dest.read_text())["used_percent"], 0)
            feed(tmp, root, 100)
            good = dest.read_bytes()
            self.assertEqual(json.loads(good)["used_percent"], 100)
            self.assertEqual(dest.stat().st_mode & 0o777, 0o600)
            for used, path in [(101, root), (-1, root), (False, root), (50, Path(tmp) / ".claude-client")]:
                feed(tmp, path, used)
                self.assertEqual(dest.read_bytes(), good)

    def test_does_not_write_through_a_redirected_personal_root(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "home"
            home.mkdir()
            target = Path(tmp) / "other-profile" / ".claude"
            target.mkdir(parents=True)
            root = home / ".claude"
            root.symlink_to(target, target_is_directory=True)
            feed(home, root, 50)
            self.assertFalse((target / "ringbar-statusline.json").exists())

    def test_an_env_home_cannot_select_another_account(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / ".claude"
            root.mkdir()
            subprocess.run([SCRIPT], input='{"rate_limits":{"seven_day":{"used_percentage":52}}}',
                           text=True, check=True, env={**os.environ, "HOME": tmp, "CLAUDE_CONFIG_DIR": str(root)})
            self.assertFalse((root / "ringbar-statusline.json").exists())

    def test_writes_only_allowance_fields_to_the_opened_directory(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / ".claude"
            root.mkdir()
            original = Path(tmp) / "original"
            other = Path(tmp) / "other"
            other.mkdir()
            directory = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
            try:
                root.rename(original)
                root.symlink_to(other, target_is_directory=True)
                tee.write('{"rate_limits":{"seven_day":{"used_percentage":24,"resets_at":{"unexpected":1}}}}',
                          directory)
            finally:
                os.close(directory)
            saved = json.loads((original / "ringbar-statusline.json").read_text())
            self.assertEqual(set(saved), {"used_percent", "observed_at", "resets_at"})
            self.assertIsNone(saved["resets_at"])
            self.assertEqual(saved["used_percent"], 24)
            self.assertEqual(list(other.iterdir()), [])
