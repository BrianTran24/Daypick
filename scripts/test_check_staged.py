"""Offline integration tests against an isolated index, including real commit hooks."""
import gzip
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
HOOK = ROOT / "scripts/check_staged.py"


class StagedTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="daypick-hooks-")
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        self.env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull)
        self.git("init", "-q")
        self.git("config", "user.name", "Daypick Test")
        self.git("config", "user.email", "fixture@example.com")
        shutil.copy(ROOT / ".gitignore", self.repo)
        self.run_hook("--install")

    def command(self, *args, ok=True, **env):
        result = subprocess.run(args, cwd=self.repo, env={**self.env, **env},
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.assertEqual(result.returncode == 0, ok, f"unexpected status {result.returncode}")
        return result.stdout + result.stderr

    def git(self, *args, **kwargs):
        return self.command("git", *args, **kwargs)

    def run_hook(self, *args, **kwargs):
        return self.command(sys.executable, "-B", HOOK, *args, **kwargs)

    def stage(self, name, data):
        path = self.repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        self.git("add", "-f", "--", name)
        return path

    def test_index_not_worktree(self):
        fake = b"ghp_" + b"x" * 36
        path = self.stage("a\nb.swift", fake)
        path.write_bytes(b"safe")
        out = self.git("commit", "-qm", "unsafe", ok=False)
        self.assertIn(b"GitHub", out)
        self.assertNotIn(fake, out)
        self.git("add", "-A")
        path.write_bytes(fake)
        self.git("commit", "-qm", "only staged data")
        self.assertEqual(self.git("show", "HEAD:a\nb.swift"), b"safe")
        self.git("rm", "-qf", "--", path.name)
        self.git("commit", "-qm", "safe deletion")

    def test_paths(self):
        for name in (".idea/local.xml", "Preview/xcuserdata/x", ".env.local", "keys/release.key",
                     "workspace.json", "collaboration.json", "Backups/file", "cache.enc",
                     "DaypickPreview/DaypickPreview.xcodeproj/project.xcproj"):
            with self.subTest(name=name):
                self.git("check-ignore", "-q", "--", name)
                self.stage(name, b"safe")
                self.run_hook(ok=False)
                self.git("rm", "--cached", "-q", "--", name)
        self.stage(".env.example", b"NAME=")
        self.stage("macos/Info.plist", b"DaypickGitHubClientID DaypickUpdatePublicKey")
        self.run_hook()

    def test_credentials(self):
        token = b"github_pat_" + b"x" * 82
        for data in (token, gzip.compress(token), b"-----BEGIN " + b"OPENSSH PRIVATE KEY-----",
                     b"client_secret=" + b"Z"*40, b"https://" + b"name:example@host.test",
                     b"person@" + b"gmail.com", b"/Users" + b"/fixture/secret",
                     b"DEVELOPMENT_TEAM = " + b"A"*10, ("gho_" + "x"*36).encode("utf-16")):
            with self.subTest(size=len(data)):
                self.stage("tests/GitTests.swift", data)
                out = self.run_hook(ok=False)
                self.assertNotIn(data, out)
                self.assertNotIn(token, out)

    def test_author_and_committer(self):
        self.stage("ok", b"safe")
        for role in ("GIT_AUTHOR_EMAIL", "GIT_COMMITTER_EMAIL"):
            address = "person@" + "gmail.com"
            out = self.git("commit", "-qm", "private", ok=False, **{role: address})
            self.assertNotIn(address.encode(), out)
        self.git("commit", "-qm", "safe", GIT_AUTHOR_EMAIL="42+test@users.noreply.github.com")

    def test_preserve_other_hooks(self):
        self.run_hook("--install")
        installed = self.repo / ".git/hooks/pre-commit"
        installed.write_bytes(b"existing")
        self.run_hook("--install", ok=False)
        self.assertEqual(installed.read_bytes(), b"existing")
        self.git("config", "core.hooksPath", "other")
        self.run_hook("--install", ok=False)
        self.assertFalse((self.repo / "other/pre-commit").exists())


if __name__ == "__main__":
    unittest.main()
