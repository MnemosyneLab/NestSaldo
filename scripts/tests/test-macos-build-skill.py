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
        return subprocess.check_output(["git", "-c", "commit.gpgsign=false", *args], cwd=self.root)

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

    def test_reproducible_across_time_zones_and_matches_bundled_skill(self):
        self.skill.joinpath("references/usage.md").chmod(0o755)
        self.commit("1.2.3\n", "Snapshot.\n")
        output = self.root / "dist/nestsaldo-skill-1.2.3.zip"
        self.env["TZ"] = "UTC0"
        self.assert_package("1.2.3", "Snapshot.\n")
        first = output.read_bytes()
        self.env["TZ"] = "EST5"
        self.assert_package("1.2.3", "Snapshot.\n")
        self.assertEqual(first, output.read_bytes())
        with zipfile.ZipFile(output) as archive:
            self.assertEqual({e.date_time for e in archive.infolist()}, {(2026, 1, 1, 0, 0, 0)})
            entry = archive.getinfo("nestsaldo/references/usage.md")
            self.assertEqual(entry.external_attr >> 16, 0o100755)

        resources = self.root / "Resources"
        subprocess.run(
            [sys.executable, str(SCRIPT.with_name("bundle-skill")), str(resources), "--source", str(self.skill)],
            check=True, capture_output=True,
        )
        self.assertEqual(first, (resources / output.name).read_bytes())

    def test_rejects_tracked_symlinks(self):
        (self.skill / "references/link.md").symlink_to("../SKILL.md")
        self.commit("1.2.3\n", "Snapshot.\n")
        result = self.run_script("package-skill")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("regular tracked skill file", result.stderr)
        self.assertFalse((self.root / "dist").exists())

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


class BundleSkillTests(unittest.TestCase):
    BUNDLE_SCRIPT = Path(__file__).resolve().parents[1] / "build/bundle-skill"

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.source = self.root / "skills/nestsaldo"
        (self.source / "agents").mkdir(parents=True)
        (self.source / "assets").mkdir()
        (self.source / "references").mkdir()
        (self.source / "VERSION").write_text("3.0.29\n")
        (self.source / "SKILL.md").write_text("# NestSaldo\n")
        (self.source / "agents/openai.yaml").write_text("interface: {}\n")
        (self.source / "assets/avatar.png").write_bytes(b"\x89PNG\r\n\x1a\n")
        (self.source / "references/connection.md").write_text("Guide.\n")
        (self.source / ".DS_Store").write_bytes(b"ignored")
        self.resources = self.root / "Resources"

    def run_bundle(self):
        return subprocess.run(
            [sys.executable, str(self.BUNDLE_SCRIPT), str(self.resources), "--source", str(self.source)],
            cwd=self.root, text=True, capture_output=True,
        )

    def test_bundles_matching_skill_and_cleans_stale_versions(self):
        self.resources.mkdir()
        stale = self.resources / "nestsaldo-skill-3.0.28.zip"
        stale.write_bytes(b"old")
        unrelated = self.resources / "other.txt"
        unrelated.write_text("keep")

        result = self.run_bundle()
        self.assertEqual(result.returncode, 0, result.stderr)
        output = self.resources / "nestsaldo-skill-3.0.29.zip"
        self.assertEqual(result.stdout.strip(), str(output))
        self.assertTrue(output.is_file())
        self.assertFalse(stale.exists())
        self.assertTrue(unrelated.is_file())
        with zipfile.ZipFile(output) as archive:
            self.assertIsNone(archive.testzip())
            self.assertEqual(
                {entry.filename: archive.read(entry) for entry in archive.infolist()},
                {
                    "nestsaldo/": b"",
                    "nestsaldo/VERSION": b"3.0.29\n",
                    "nestsaldo/SKILL.md": b"# NestSaldo\n",
                    "nestsaldo/agents/openai.yaml": b"interface: {}\n",
                    "nestsaldo/assets/avatar.png": b"\x89PNG\r\n\x1a\n",
                    "nestsaldo/references/connection.md": b"Guide.\n",
                },
            )

    def test_rejects_invalid_version_and_symlinks(self):
        (self.source / "VERSION").write_text("3.0\n")
        result = self.run_bundle()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("expected major.minor.patch", result.stderr)

        (self.source / "VERSION").write_text("3.0.29\n")
        (self.source / "references/link.md").symlink_to(self.source / "SKILL.md")
        result = self.run_bundle()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("regular Skill file", result.stderr)


if __name__ == "__main__":
    unittest.main()
