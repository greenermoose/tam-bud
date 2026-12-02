"""Unit tests for --cultivar <name|version> resolution and bare tam grow."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import build as grow_build
import main as grow_main


def git(repo, *args):
    env = {
        "PATH": "/usr/bin:/bin",
        "GIT_AUTHOR_NAME": "Test",
        "GIT_AUTHOR_EMAIL": "test@example.invalid",
        "GIT_COMMITTER_NAME": "Test",
        "GIT_COMMITTER_EMAIL": "test@example.invalid",
    }
    return subprocess.check_output(["/usr/bin/git", "-C", str(repo), *args], env=env, text=True).strip()


class CultivarResolutionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.repo = Path(self.tmp.name) / "tamlinux"
        self.repo.mkdir()
        git(self.repo, "init", "-q")

        (self.repo / "VERSION").write_text("0.6.42\n")
        (self.repo / "CULTIVAR").write_text("KBN WB\n")
        git(self.repo, "add", "VERSION", "CULTIVAR")
        git(self.repo, "commit", "-q", "-m", "0.6.42")
        self.rev_06 = git(self.repo, "rev-parse", "HEAD")
        git(self.repo, "tag", "0.6.42")

        (self.repo / "VERSION").write_text("0.7.10\n")
        (self.repo / "CULTIVAR").write_text("Northern Torch\n")
        git(self.repo, "add", "VERSION", "CULTIVAR")
        git(self.repo, "commit", "-q", "-m", "0.7.10")
        self.rev_07 = git(self.repo, "rev-parse", "HEAD")

    def test_default_resolves_to_head(self):
        self.assertEqual(grow_build.resolve_cultivar_ref(self.repo), self.rev_07)

    def test_resolve_by_exact_version_tag(self):
        self.assertEqual(grow_build.resolve_cultivar_ref(self.repo, cultivar="0.6.42"), self.rev_06)

    def test_resolve_by_minor_version_prefix(self):
        self.assertEqual(grow_build.resolve_cultivar_ref(self.repo, cultivar="0.6"), self.rev_06)

    def test_resolve_by_cultivar_name_case_insensitive(self):
        self.assertEqual(grow_build.resolve_cultivar_ref(self.repo, cultivar="kbn wb"), self.rev_06)
        self.assertEqual(grow_build.resolve_cultivar_ref(self.repo, cultivar="Northern Torch"), self.rev_07)

    def test_unknown_cultivar_raises(self):
        with self.assertRaisesRegex(ValueError, "unknown cultivar"):
            grow_build.resolve_cultivar_ref(self.repo, cultivar="NoSuchCultivar")

    def test_bare_grow_dispatches_to_do_grow_with_cultivar(self):
        with patch.object(grow_main, "do_grow") as mock_grow:
            grow_main.main(["--cultivar", "Northern Torch", "--root", self.tmp.name])
            mock_grow.assert_called_once()
            self.assertEqual(mock_grow.call_args.kwargs["cultivar"], "Northern Torch")


if __name__ == "__main__":
    unittest.main()
