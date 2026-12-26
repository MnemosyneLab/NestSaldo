"""Check cache forwarding through the packaging and QA entry points on Linux or macOS."""

import itertools
import json
import os
import platform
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
    @unittest.skipUnless(platform.system() == "Darwin" and platform.machine() == "arm64", "requires the Apple Silicon toolchain")
    def test_public_headers_invalidate_a_warm_go_archive(self):
        with tempfile.TemporaryDirectory() as directory:
            project = Path(directory).resolve()
            shutil.copytree(ROOT / "backend", project / "backend", symlinks=True)
            include = project / "bridge/include"
            shutil.copytree(ROOT / "bridge/include", include)
            scripts = project / "scripts/build"
            scripts.mkdir(parents=True)
            build = scripts / "build-native-bridge"
            shutil.copy2(ROOT / "scripts/build/build-native-bridge", build)
            command = os.environ.get("GO_EXECUTABLE", "go")
            headers = subprocess.check_output(
                [command, "list", "-mod=readonly", "-f", '{{join .HFiles "\\n"}}', "./cmd/nestsaldo-bridge"],
                cwd=project / "backend", text=True
            ).splitlines()
            self.assertTrue({header.name for header in include.glob("*.h")}.issubset(headers))

            seed = project / "empty"
            subprocess.run([command, "run", "-mod=readonly", "./cmd/native-overview-qa-seed",
                            "-dir", seed, "-scenario", "empty"], cwd=project / "backend",
                           stdout=subprocess.DEVNULL, check=True)
            output = project / "archive"

            def build_and_open():
                subprocess.run([build, output], check=True)
                subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-I", include, ROOT / "bridge/tests/bridge.c",
                                output / "libnestsaldo.a", "-framework", "CoreFoundation", "-framework", "Security",
                                "-o", output / "check"], check=True)
                subprocess.run([output / "check", seed / "ledger.sqlite3", seed / "preferences.json"],
                               stdout=subprocess.DEVNULL, check=True)

            build_and_open()
            header = include / "NestSaldoBridge.h"
            lines = header.read_text().splitlines(keepends=True)
            for i, line in enumerate(lines):
                if line.startswith("#define NESTSALDO_ABI_VERSION "):
                    lines[i] = f"#define NESTSALDO_ABI_VERSION {int(line.split()[-1]) + 1}\n"
                    break
            else:
                self.fail("missing public ABI version")
            header.write_text("".join(lines))
            build_and_open()

    def test_native_seed_builds_inherit_cache_settings(self):
        with tempfile.TemporaryDirectory() as directory:
            project = Path(directory).resolve()
            capture = project / "captured.json"
            # Stop at the seed build, before creating any ledger or running Swift.
            fake_command(project / "go", """
                import json, os, sys
                from pathlib import Path
                assert sys.argv[1] == "build" and sys.argv[-1] == "./cmd/native-overview-qa-seed"
                Path(os.environ["CACHE_CAPTURE"]).write_text(json.dumps(
                    {key: os.environ.get(key) for key in ("GOCACHE", "GOMODCACHE")}
                ))
                sys.exit(42)
            """)
            fake_command(project / "xcrun", 'print("/mock-sdk")')
            for script, argument in (("scripts/qa/native-accounts-qa", "prepare"),
                                     ("scripts/tests/test-native-management-client", "accounts")):
                entry = project / argument / script
                (project / argument / "backend").mkdir(parents=True)
                entry.parent.mkdir(parents=True)
                shutil.copy2(ROOT / script, entry)
                for flags in itertools.product((False, True), repeat=2):
                    with self.subTest(script=script, overrides=flags):
                        env = os.environ.copy()
                        env.pop("NESTSALDO_BRIDGE_SEED", None)
                        env.update(PATH=str(project) + os.pathsep + env["PATH"],
                                   GO_EXECUTABLE=str(project / "go"), CACHE_CAPTURE=str(capture))
                        expected = dict.fromkeys(CACHE_NAMES)
                        for name, enabled in zip(CACHE_NAMES, flags):
                            env.pop(name, None)
                            if enabled:
                                env[name] = expected[name] = str(project / (name + " override"))
                        capture.unlink(missing_ok=True)
                        result = subprocess.run([entry, argument], cwd=project, env=env,
                                                capture_output=True, text=True)
                        self.assertEqual(result.returncode, 42, result.stdout + result.stderr)
                        self.assertEqual(json.loads(capture.read_text()), expected)
                        for path in ("go-cache", "go-mod", "native-accounts/go-cache"):
                            self.assertFalse((project / argument / ".build" / path).exists())

    def test_release_and_qa_preserve_independent_cache_overrides(self):
        with tempfile.TemporaryDirectory() as directory:
            project = Path(directory).resolve() / "project"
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
                import os
                from pathlib import Path
                import plistlib
                import subprocess
                import sys

                args = sys.argv[1:]
                Path(os.environ["ARGS_CAPTURE"]).write_text("\\n".join(args))
                derived = Path(args[args.index("-derivedDataPath") + 1])
                subprocess.run(["scripts/build/build-native-bridge", str(derived / "bridge")], check=True)
                name = next(arg.split("=", 1)[1] for arg in args if arg.startswith("PRODUCT_NAME="))
                bundle_id = next(arg.split("=", 1)[1] for arg in args if arg.startswith("PRODUCT_BUNDLE_IDENTIFIER="))
                contents = derived / "Build/Products/Release" / (name + ".app") / "Contents"
                contents.mkdir(parents=True, exist_ok=True)
                Path(os.environ["DERIVED_CAPTURE"]).write_text(str(derived))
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
            fake_command(tools / "ditto", """
                import shutil
                import sys
                shutil.copytree(sys.argv[1], sys.argv[2])
            """)

            capture = Path(directory) / "cache.json"
            derived_capture = Path(directory) / "derived.txt"
            args_capture = Path(directory) / "args.txt"
            for qa, build_cache, mod_cache, fresh, fast in itertools.product((False, True), repeat=5):
                with self.subTest(qa=qa, build_cache=build_cache, mod_cache=mod_cache, fresh=fresh, fast=fast):
                    env = {key: value for key, value in os.environ.items() if key not in CACHE_NAMES}
                    env.update(
                        PATH=str(tools) + os.pathsep + env["PATH"], GO_EXECUTABLE=str(tools / "go"),
                        SDKROOT=directory, CACHE_CAPTURE=str(capture),
                        DERIVED_CAPTURE=str(derived_capture),
                        ARGS_CAPTURE=str(args_capture),
                    )
                    expected = dict.fromkeys(CACHE_NAMES)
                    for name, enabled in zip(CACHE_NAMES, (build_cache, mod_cache)):
                        if enabled:
                            env[name] = expected[name] = str(Path(directory) / (name + " override"))
                    command = [sys.executable, str(build_scripts / "macos-build"), "package"]
                    if qa:
                        command.append("--qa")
                    if fresh:
                        command.append("--fresh")
                    if fast:
                        command.append("--fast")
                    result = subprocess.run(command, env=env, capture_output=True, text=True)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(json.loads(capture.read_text()), expected)
                    derived = Path(derived_capture.read_text())
                    cache = project / ".build" / (("macos-fast" if fast else "macos-release") + ("-qa" if qa else ""))
                    name = "NestSaldo QA.app" if qa else "NestSaldo.app"
                    args = args_capture.read_text().splitlines()
                    self.assertEqual("SWIFT_COMPILATION_MODE=incremental" in args, fast)
                    self.assertEqual("SWIFT_OPTIMIZATION_LEVEL=-Onone" in args, fast)
                    if not fresh:
                        self.assertTrue((cache / "Build/Products/Release" / name).is_dir())
                    self.assertTrue((project / "dist" / name).is_dir())
                    if fresh:
                        self.assertNotEqual(derived, cache)
                        self.assertFalse(derived.exists())
                    else:
                        self.assertEqual(derived, cache)
                    self.assertFalse((project / ".build/go-cache").exists())
                    self.assertFalse((project / ".build/go-mod").exists())


if __name__ == "__main__":
    unittest.main()
