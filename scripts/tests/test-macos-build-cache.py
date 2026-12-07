"""Check cache forwarding through the local packaging entry point on Linux or macOS."""

import itertools
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest


ROOT = Path(__file__).resolve().parents[2]
CACHE_NAMES = ("GOCACHE", "GOMODCACHE")


def fake_command(path, body):
    source = textwrap.dedent(body).lstrip()
    path.write_text(f"#!{sys.executable}\n{source}")
    path.chmod(0o700)


class PackagingCacheTests(unittest.TestCase):
    def test_release_and_qa_preserve_independent_cache_overrides(self):
        with tempfile.TemporaryDirectory() as directory:
            project = Path(directory) / "project"
            build_scripts = project / "scripts/build"
            build_scripts.mkdir(parents=True)
            (project / "backend").mkdir()
            for name in ("macos-build", "build-native-bridge"):
                shutil.copy2(ROOT / "scripts/build" / name, build_scripts / name)

            tools = Path(directory) / "bin"
            tools.mkdir()
            fake_command(tools / "go", """
                import json
                import os
                from pathlib import Path
                import sys

                output = Path(sys.argv[sys.argv.index("-o") + 1])
                output.touch()
                output.with_suffix(".h").touch()
                Path(os.environ["CACHE_CAPTURE"]).write_text(json.dumps(
                    {name: os.environ.get(name) for name in ("GOCACHE", "GOMODCACHE")}
                ))
            """)
            fake_command(tools / "xcodebuild", """
                from pathlib import Path
                import plistlib
                import subprocess
                import sys

                args = sys.argv[1:]
                derived = Path(args[args.index("-derivedDataPath") + 1])
                subprocess.run(["scripts/build/build-native-bridge", str(derived / "bridge")], check=True)
                name = next(arg.split("=", 1)[1] for arg in args if arg.startswith("PRODUCT_NAME="))
                bundle_id = next(arg.split("=", 1)[1] for arg in args if arg.startswith("PRODUCT_BUNDLE_IDENTIFIER="))
                contents = derived / "Build/Products/Release" / (name + ".app") / "Contents"
                contents.mkdir(parents=True)
                with (contents / "Info.plist").open("wb") as handle:
                    plistlib.dump({
                        "CFBundleName": name, "CFBundleDisplayName": name,
                        "CFBundleExecutable": name, "CFBundleIdentifier": bundle_id,
                    }, handle)
            """)
            fake_command(tools / "xcrun", """
                import sys
                print("arm64" if "lipo" in sys.argv else "/usr/bin/cc")
            """)
            fake_command(tools / "codesign", "pass\n")

            capture = Path(directory) / "cache.json"
            for qa, build_cache, mod_cache in itertools.product((False, True), repeat=3):
                with self.subTest(qa=qa, build_cache=build_cache, mod_cache=mod_cache):
                    env = {key: value for key, value in os.environ.items() if key not in CACHE_NAMES}
                    env.update(
                        PATH=str(tools) + os.pathsep + env["PATH"], GO_EXECUTABLE=str(tools / "go"),
                        SDKROOT=directory, CACHE_CAPTURE=str(capture),
                    )
                    expected = dict.fromkeys(CACHE_NAMES)
                    for name, enabled in zip(CACHE_NAMES, (build_cache, mod_cache)):
                        if enabled:
                            env[name] = expected[name] = str(Path(directory) / (name + " override"))
                    command = [sys.executable, str(build_scripts / "macos-build"), "package"]
                    if qa:
                        command.append("--qa")
                    result = subprocess.run(command, env=env, capture_output=True, text=True)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(json.loads(capture.read_text()), expected)
                    self.assertFalse((project / ".build/go-cache").exists())
                    self.assertFalse((project / ".build/go-mod").exists())


if __name__ == "__main__":
    unittest.main()
