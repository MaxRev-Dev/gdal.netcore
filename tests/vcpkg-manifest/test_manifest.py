import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[2] / "shared/scripts/vcpkg-manifest.py"


class ManifestTest(unittest.TestCase):
    def test_hash_tracks_reachable_root_features(self):
        def root_dependency(feature):
            return {"name": "test-project", "features": [feature], "default-features": False}

        manifest = {
            "name": "test-project",
            "dependencies": [root_dependency("core-tools")],
            "default-features": [{"name": "tools", "platform": "linux"}],
            "features": {
                "linux-dynamic": {"dependencies": [root_dependency("common")]},
                "common": {"dependencies": [root_dependency("nested")]},
                "nested": {"dependencies": ["zlib"]},
                "core-tools": {"dependencies": ["expat"]},
                "tools": {"dependencies": [root_dependency("common")]},
                "windows-dynamic": {"dependencies": ["openssl"]},
            },
        }
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "vcpkg.json"
            command = [sys.executable, str(SCRIPT), str(path), "linux-dynamic"]
            path.write_text(json.dumps(manifest), encoding="utf-8")
            data = subprocess.check_output(command)
            self.assertEqual(set(json.loads(data)["features"]), set(manifest["features"]) - {"windows-dynamic"})
            digest = subprocess.check_output([*command, "--hash"], text=True).strip()
            self.assertEqual(digest, hashlib.sha256(data).hexdigest())

            manifest["features"]["windows-dynamic"]["dependencies"].append("geos")
            path.write_text(json.dumps(manifest), encoding="utf-8")
            self.assertEqual(digest, subprocess.check_output([*command, "--hash"], text=True).strip())

            manifest["features"]["nested"]["dependencies"].append("geos")
            path.write_text(json.dumps(manifest), encoding="utf-8")
            self.assertNotEqual(digest, subprocess.check_output([*command, "--hash"], text=True).strip())


if __name__ == "__main__":
    unittest.main()
