"""Focused tests for tools/update.py (non-interactive make update)."""

import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path

UPDATE_SCRIPT = Path(__file__).resolve().parents[1] / "tools" / "update.py"

SPEC = importlib.util.spec_from_file_location("tam_update", UPDATE_SCRIPT)
update_mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(update_mod)


ALOT_ROADMAP = """# tam-alot roadmap

Tam-alot owns Volume 1 of the offline Tamlinux Guide.

- **Current version:** `0.147.1` (branch `dev`)
- **Progress:** The initial split is in development.
- **Versioning:** VERSION continues the corpus version series.

## Phase summary

| Phase | Versions | Goal | Plan | Status |
| --- | --- | --- | --- | --- |
| PH01 | 0.147.1 | Establish Volume 1 | [P01-volume-one.md](plans/P01-volume-one.md) | In progress |

## Phases and milestones

### Phase PH01: Establish Volume 1 (0.147.1) — [P01-volume-one.md](plans/P01-volume-one.md)

| Version | Milestone | Status |
| --- | --- | --- |
| 0.147.1 | Move extended Guide and reference data into tam-alot | In progress |
"""


def bud_changes(corpus=(), command=(), other=()):
    paths = list(corpus) + list(command) + list(other)
    return {"paths": paths, "untracked": set(paths), "corpus": list(corpus),
            "command": list(command), "other": list(other), "excluded": []}


class DefaultSummaryTest(unittest.TestCase):
    def test_single_page(self):
        bud = bud_changes(corpus=["knowledge/glossary/d/d-bus.html"])
        alot = bud_changes()
        self.assertEqual(update_mod.default_summary(bud, alot),
                         "Update knowledge/glossary/d/d-bus.html")

    def test_single_alot_page_names_repo(self):
        bud = bud_changes()
        alot = bud_changes(corpus=["knowledge/glossary/d/d-bus.html"])
        self.assertEqual(update_mod.default_summary(bud, alot),
                         "Update tam-alot/knowledge/glossary/d/d-bus.html")

    def test_multiple_pages_count(self):
        bud = bud_changes(corpus=["knowledge/a.html", "knowledge/b.html"])
        self.assertEqual(update_mod.default_summary(bud, bud_changes()), "Update 2 Guide pages")

    def test_forced_summary_wins(self):
        bud = bud_changes(corpus=["knowledge/a.html"])
        self.assertEqual(update_mod.default_summary(bud, bud_changes(), "Fix D-Bus page"),
                         "Fix D-Bus page")

    def test_mixed_changes_generic(self):
        bud = bud_changes(corpus=["knowledge/a.html"], command=["src/tam.c"])
        self.assertEqual(update_mod.default_summary(bud, bud_changes()), "Update Guide and tooling")


class ScopeCoversTest(unittest.TestCase):
    def test_exact_and_child(self):
        self.assertTrue(update_mod.scope_covers("tam-alot", "tam-alot/Makefile", "Makefile"))
        self.assertTrue(update_mod.scope_covers("tam-bud", "tam-bud/knowledge", "knowledge/a.html"))

    def test_bare_repo_covers_all(self):
        self.assertTrue(update_mod.scope_covers("tam-alot", "tam-alot", "knowledge/a.html"))

    def test_sibling_path_does_not_cover(self):
        self.assertFalse(update_mod.scope_covers("tam-alot", "tam-alot/Makefile", "knowledge/a.html"))
        self.assertFalse(update_mod.scope_covers("tam-bud", "tam-bud/src", "knowledge/a.html"))


class AlotBumpTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        (self.root / "VERSION").write_text("0.147.2\n", encoding="utf-8")
        (self.root / "ROADMAP.md").write_text(ALOT_ROADMAP, encoding="utf-8")

    def tearDown(self):
        self.tmp.cleanup()

    def test_bump_updates_version_and_stale_roadmap(self):
        touched = update_mod.bump_alot_version(self.root, "0.147.2", "0.147.3")
        self.assertEqual(sorted(touched), ["ROADMAP.md", "VERSION"])
        self.assertEqual((self.root / "VERSION").read_text(encoding="utf-8"), "0.147.3\n")
        roadmap = (self.root / "ROADMAP.md").read_text(encoding="utf-8")
        self.assertIn("**Current version:** `0.147.3`", roadmap)
        self.assertIn("| PH01 | 0.147.3 |", roadmap)
        self.assertIn("Establish Volume 1 (0.147.3)", roadmap)
        self.assertIn("| 0.147.3 | Move extended Guide", roadmap)
        self.assertNotIn("0.147.1", roadmap)
        self.assertNotIn("0.147.2", roadmap)

    def test_missing_roadmap_row_fails_without_writing(self):
        (self.root / "ROADMAP.md").write_text("# tam-alot roadmap\n\nNo version rows here.\n",
                                              encoding="utf-8")
        with self.assertRaises(Exception):
            update_mod.bump_alot_version(self.root, "0.147.2", "0.147.3")
        self.assertEqual((self.root / "VERSION").read_text(encoding="utf-8"), "0.147.2\n")


class ParseArgsTest(unittest.TestCase):
    def test_defaults(self):
        parsed = update_mod.parse_args([])
        self.assertEqual(parsed.prefix, "~/.local")
        self.assertFalse(parsed.minor)
        self.assertFalse(parsed.no_push)
        self.assertFalse(parsed.dry_run)
        self.assertIsNone(parsed.summary)


class CommitRepoGuardTest(unittest.TestCase):
    def test_empty_paths_refuses_instead_of_empty_git_commit(self):
        import dev as dev_mod
        with self.assertRaises(dev_mod.DevError):
            update_mod.commit_repo(Path("/nonexistent"), [], set(), "Update nothing")


if __name__ == "__main__":
    unittest.main()
