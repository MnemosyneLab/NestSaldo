"""Exercise standalone Skill packaging using a temporary Git repository."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile


SCRIPT = Path(__file__).resolve().parents[1] / "build/macos-build"


class PackageSkillTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.script = self.root / "scripts/build/macos-build"
        self.script.parent.mkdir(parents=True)
        shutil.copy2(SCRIPT, self.script)
        self.git("init", "-q")
        self.git("config", "user.name", "Packaging Test")
        self.git("config", "user.email", "packaging-test@example.invalid")
        self.skill = self.root / "skills/nestsaldo"
        (self.skill / "agents").mkdir(parents=True)
        (self.skill / "assets").mkdir()
        (self.skill / "references").mkdir()
        (self.skill / "agents/openai.yaml").write_text("interface: {}\n")
        (self.skill / "references/usage.md").write_text("Tracked reference.\n")
        (self.skill / "assets/avatar.png").write_bytes(b"\x89PNG\r\n\x1a\n\x00\xff")
        (self.root / ".mcp.json").write_text("{}\n")
        self.env = os.environ.copy()
        tools = self.root / "tools"
        tools.mkdir()
        for tool in ("xcodebuild", "xcrun", "swift", "swiftc", "go"):
            stub = tools / tool
            stub.write_text("#!/bin/sh\nexit 99\n")
            stub.chmod(0o700)
        self.env["PATH"] = str(tools) + os.pathsep + self.env["PATH"]

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.root)

    def commit(self, version, content):
        (self.skill / "VERSION").write_text(version)
        (self.skill / "SKILL.md").write_text(content)
        self.git("add", "--", "skills/nestsaldo", ".mcp.json")
        self.git("commit", "-qm", "Add skill snapshot")
        return self.git("rev-parse", "HEAD").decode().strip()

    def run_script(self, *args):
        return subprocess.run(
            [sys.executable, str(self.script), *args],
            cwd=self.root, env=self.env, text=True, capture_output=True,
        )

    def assert_package(self, version, content, *args):
        result = self.run_script("package-skill", *args)
        self.assertEqual(result.returncode, 0, result.stderr)
        output = self.root / "dist" / f"nestsaldo-skill-{version}.zip"
        self.assertEqual(result.stdout.strip(), str(output))
        with zipfile.ZipFile(output) as archive:
            self.assertIsNone(archive.testzip())
            self.assertEqual(
                {entry.filename: archive.read(entry) for entry in archive.infolist()},
                {
                    "nestsaldo/": b"",
                    "nestsaldo/VERSION": (version + "\n").encode(),
                    "nestsaldo/SKILL.md": content.encode(),
                    "nestsaldo/agents/openai.yaml": b"interface: {}\n",
                    "nestsaldo/assets/avatar.png": b"\x89PNG\r\n\x1a\n\x00\xff",
                    "nestsaldo/references/usage.md": b"Tracked reference.\n",
                },
            )
        self.assertFalse((self.root / ".build").exists())

    def test_packages_one_commit_and_ignores_working_tree(self):
        old = self.commit("1.2.3\n", "First snapshot.\n")
        self.commit("2.0.0\n", "Second snapshot.\n")
        (self.skill / "VERSION").write_text("9.9.9\n")
        (self.skill / "SKILL.md").write_text("Dirty working tree.\n")
        (self.skill / "references/usage.md").unlink()
        (self.skill / "references/local.md").write_text("Untracked.\n")
        self.git("add", "--", "skills/nestsaldo/VERSION")
        self.assert_package("2.0.0", "Second snapshot.\n")
        self.assert_package("1.2.3", "First snapshot.\n", "--ref", old)

    def test_rejects_invalid_committed_version(self):
        self.commit("../1.2.3\n", "Snapshot.\n")
        result = self.run_script("package-skill")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("expected major.minor.patch", result.stderr)
        self.assertFalse((self.root / "dist").exists())

    def test_existing_app_options_are_still_available(self):
        result = self.run_script("package", "--qa", "--fresh", "--help")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("--qa", result.stdout)
        self.assertIn("--fresh", result.stdout)


if __name__ == "__main__":
    unittest.main()
