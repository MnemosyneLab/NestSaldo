#!/usr/bin/env python3
"""Exercise path selection against real merge commits and missing bases."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'workflows/ci-paths.sh'

class Paths(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.git('init', '-q')
        self.git('config', 'user.email', 'test@example.com')
        self.git('config', 'user.name', 'Test')
        self.write('macOS/NestSaldo/View.swift')
        self.write('backend/old.go')
        self.git('add', '.')
        self.git('commit', '-qm', 'base')
        self.base = self.git('rev-parse', 'HEAD').strip()
        self.git('checkout', '-qb', 'feature')

    def git(self, *args):
        return subprocess.check_output(['git', '-c', 'commit.gpgsign=false', *args], cwd=self.root, text=True)

    def write(self, path):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text('change\n')

    def commit(self):
        self.git('add', '-A')
        self.git('commit', '-qm', 'change')

    def select(self, event='pull_request', before=''):
        output = self.root / 'output'
        env = dict(os.environ, EVENT=event, PUSH_BEFORE=before, RUNNER_TEMP=str(self.root), GITHUB_OUTPUT=str(output))
        subprocess.run(['bash', str(SCRIPT)], cwd=self.root, env=env, check=True, stdout=subprocess.DEVNULL)
        return dict(line.split('=') for line in output.read_text().splitlines())

    def merge(self):
        self.git('checkout', '-q', '--detach', self.base)
        self.git('merge', '-q', '--no-ff', 'feature', '-m', 'merge')

    def test_swift_only(self):
        self.write('macOS/NestSaldo/View.swift')
        (self.root / 'macOS/NestSaldo/View.swift').write_text('new\n')
        self.commit(); self.merge()
        self.assertEqual(self.select(), {'go':'false', 'macos':'true', 'header_cache':'false'})
        self.assertEqual(self.select('push', self.base)['header_cache'], 'true')

    def test_skill_only(self):
        self.write('skills/nestsaldo/SKILL.md')
        self.commit(); self.merge()
        self.assertEqual(self.select(), {'go':'true', 'macos':'false', 'header_cache':'false'})

    def test_first_commit_and_rename_delete(self):
        self.git('mv', 'backend/old.go', 'backend/new.go')
        self.commit()
        self.write('macOS/NestSaldo/Another.swift')
        self.commit(); self.merge()
        self.assertEqual(self.select(), {'go':'true', 'macos':'true', 'header_cache':'true'})

    def test_deleted_backend(self):
        self.git('rm', '-q', 'backend/old.go')
        self.commit(); self.merge()
        self.assertEqual(self.select()['header_cache'], 'true')

    def test_unavailable_base(self):
        self.assertEqual(self.select('push', ''), {'go':'true', 'macos':'true', 'header_cache':'true'})
        self.assertEqual(self.select(), {'go':'true', 'macos':'true', 'header_cache':'true'})

    def test_workflow_and_build_configuration(self):
        for path in ('.github/workflows/ci.yml', 'scripts/build/example', 'bridge/include/a.h', 'macOS/NestSaldo.xcodeproj/project.pbxproj'):
            with self.subTest(path=path):
                self.write(path); self.commit(); self.merge()
                self.assertEqual(self.select()['header_cache'], 'true')
                self.git('checkout', '-q', 'feature')
                self.git('reset', '-q', '--hard', self.base)

if __name__ == '__main__':
    unittest.main()
