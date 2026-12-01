"""Behavioral and fixture tests for tools/dev.py (TCK11)."""

import importlib.util
import io
import json
import os
from pathlib import Path
import pty
import re
import select
import shutil
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from unittest.mock import call, patch

DEV_SCRIPT = Path(__file__).resolve().parents[1] / "tools" / "dev.py"
BUILDER = Path(__file__).resolve().parents[1] / "tools" / "build-index.py"

SPEC = importlib.util.spec_from_file_location("tam_dev", DEV_SCRIPT)
dev_mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(dev_mod)


ROADMAP_TEMPLATE = """# tam Roadmap

**Reviewed:** 2026-10-20. **Owner:** Fred (developer).
**Current Command Version:** `0.32.0`. **Current Corpus Version:** `0.33.6`.

## 2. Current state and follow-up

| Branch | Command / corpus | Meaning |
| --- | --- | --- |
| `dev` | 0.32.0 / 0.33.6 | Newest source; installed only in the developer's `~/.local` prefix. |

## 3. Delivered history

| Version | Milestone / Focus | Status | Key Delivered Capabilities |
| :--- | :--- | :--- | :--- |
| **0.32.0 command / 0.33.5 corpus** | Home-row pager keys | Done (2026-10-20) | Home-row navigation. |
| **0.33.6 corpus** | Guide root index wording | Done (2026-10-20) | Retitled Guide root index. |

## 4. Deferred direction, without reserved versions

| Idea | Note |
| --- | --- |
| Something later | Not scheduled. |
"""

DEVELOPMENT_TEMPLATE = """# tam development plan

## Decision record

Entries are dated historical decisions; the current sections and roadmap above
resolve superseded schedules. Do not execute a former plan from this history.

- **2026-10-20:** Existing decision entry.
"""

VERSION_H_TEMPLATE = """#ifndef TAM_VERSION_H
#define TAM_VERSION_H

#define TAM_COMMAND_NAME            "tam"
#define TAM_COMMAND_VERSION         "0.32.0"

#endif
"""

RUN_SH_TEMPLATE = """#!/bin/sh
set -eu
"$TAM" --version | grep -q '^tam command 0.32.0' || exit 1
"""

FIXTURE_MAKEFILE = """PREFIX ?= /usr/local
BINDIR ?= $(PREFIX)/bin

.PHONY: all command corpus test corpus-and-test libtam-check install

all: command corpus

libtam-check:
	@true

command:
	@mkdir -p build
	@printf '#!/bin/sh\\necho "tam command 0.32.0"\\n' > build/tam
	@chmod 755 build/tam

corpus:
	@python3 tools/build-index.py

test:
	@if [ -f fail_test ]; then seq 1 50; exit 1; fi
	@mkdir -p build
	@if [ -n "$(SKIP_COVERAGE_CHECK)" ]; then echo skip > build/coverage_choice; else echo run > build/coverage_choice; fi
	@echo "fixture tests ok"

corpus-check:
	@if [ -f fail_test ]; then seq 1 50; exit 1; fi
	@mkdir -p build
	@if [ -n "$(SKIP_COVERAGE_CHECK)" ]; then echo skip > build/coverage_choice; else echo run > build/coverage_choice; fi
	@if [ -n "$(SKIP_UNIT_TESTS)" ]; then echo skip > build/unit_tests_choice; else echo run > build/unit_tests_choice; fi
	@echo "fixture tests ok"

corpus-identity:
	@python3 tools/build-index.py

check-repo corpus-tool-tests:
	@true

install-corpus:
	@true

install: command corpus
	@mkdir -p $(BINDIR)
	@cp build/tam $(BINDIR)/tam
	@chmod 755 $(BINDIR)/tam
"""


def sample_page(title, track="", parent=None, crumbs=()):
    meta = [f'<meta name="track" content="{track}">']
    if parent is not None:
        meta.append(f'<meta name="parent" content="{parent}">')
    links = ['<a href="index.html">Guide</a>']
    links.extend(f'<a href="{p}">{lbl}</a>' for p, lbl in crumbs)
    nav = "" if title == "Guide" else (
        '<nav aria-label="Breadcrumb">' + " / ".join(links) + " / " + title + "</nav>"
    )
    return (
        f"<!doctype html><html><head><title>{title}</title>"
        f'<meta name="topic" content="{title.lower()}">'
        f'<meta name="summary" content="{title} summary">'
        f'<meta name="level" content="beginner">'
        + "".join(meta)
        + f"</head><body>{nav}<h1>{title}</h1></body></html>"
    )


class DevLoopTest(unittest.TestCase):
    def make_fixture(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        workspace = Path(temp.name)
        origin = workspace / "origin.git"
        root = workspace / "tam-bud"
        registry = workspace / "coordination"
        home = workspace / "home"
        dev_prefix = home / ".local"
        (dev_prefix / "bin").mkdir(parents=True)
        installed = dev_prefix / "bin/tam"
        installed.write_text('#!/bin/sh\necho "tam command 0.32.0"\n')
        installed.chmod(0o755)

        subprocess.run(["git", "init", "--bare", "-q", str(origin)], check=True)
        root.mkdir()
        (root / "knowledge" / "use").mkdir(parents=True)
        (root / "src").mkdir()
        (root / "tests").mkdir()
        (root / "tools").mkdir()
        (root / "docs" / "plans").mkdir(parents=True)

        (root / "Makefile").write_text(FIXTURE_MAKEFILE, encoding="utf-8")
        (root / "ROADMAP.md").write_text(ROADMAP_TEMPLATE, encoding="utf-8")
        (root / "README").write_text("# tam\n", encoding="utf-8")
        (root / "docs" / "plans" / "development.md").write_text(
            DEVELOPMENT_TEMPLATE, encoding="utf-8"
        )
        (root / "src" / "version.h").write_text(VERSION_H_TEMPLATE, encoding="utf-8")
        (root / "src" / "tam.c").write_text("int main(void) { return 0; }\n", encoding="utf-8")
        (root / "tests" / "run.sh").write_text(RUN_SH_TEMPLATE, encoding="utf-8")
        (root / "knowledge" / "version").write_text("0.33.6\n", encoding="utf-8")
        (root / "knowledge" / "index.html").write_text(
            sample_page("Guide"), encoding="utf-8"
        )
        (root / "knowledge" / "use" / "index.html").write_text(
            sample_page("Using", "use", "index.html"), encoding="utf-8"
        )
        (root / ".gitignore").write_text("build/\nknowledge/.build_id\n__pycache__/\n", encoding="utf-8")
        shutil.copyfile(BUILDER, root / "tools" / "build-index.py")
        shutil.copyfile(BUILDER.parent / "search_tokens.py", root / "tools" / "search_tokens.py")
        shutil.copyfile(DEV_SCRIPT, root / "tools" / "dev.py")

        self.git(root, "init", "-q", "-b", "dev")
        self.git(root, "remote", "add", "origin", str(origin))
        self.git(root, "add", ".")
        self.git(root, "commit", "-qm", "Initial commit")
        subprocess.run(
            [sys.executable, str(root / "tools" / "build-index.py"), "--root", str(root)],
            check=True,
            capture_output=True,
        )
        self.git(root, "add", "knowledge")
        self.git(root, "commit", "-qm", "Initial indexes")
        self.git(root, "push", "-q", "-u", "origin", "dev")

        env = {
            **os.environ,
            "HOME": str(home),
            "PATH": f"{dev_prefix / 'bin'}:{os.environ.get('PATH', '')}",
            "TAM_WORK_WORKSPACE": str(workspace),
            "TAM_WORK_REGISTRY": str(registry),
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_AUTHOR_NAME": "Fred Horch",
            "GIT_AUTHOR_EMAIL": "fred@example.invalid",
            "GIT_COMMITTER_NAME": "Fred Horch",
            "GIT_COMMITTER_EMAIL": "fred@example.invalid",
        }
        return root, env

    def git(self, root, *args):
        res = subprocess.run(
            [
                "git",
                "-c", "user.name=Fred Horch",
                "-c", "user.email=fred@example.invalid",
                "-c", "commit.gpgsign=false",
                *args,
            ],
            cwd=root,
            capture_output=True,
            text=True,
            check=True,
        )
        return res.stdout.strip()

    def run_dev_pty(self, root, env, inputs, extra_args=()):
        master_fd, slave_fd = pty.openpty()
        proc = subprocess.Popen(
            [sys.executable, str(DEV_SCRIPT), "--root", str(root), *extra_args],
            stdin=slave_fd,
            stdout=slave_fd,
            stderr=slave_fd,
            cwd=root,
            env=env,
            close_fds=True,
        )
        os.close(slave_fd)
        feed = list(inputs)
        output = bytearray()
        prompts = (
            b"[c]ontinue, [d]iff, [q]uit",
            b"[p]atch (default) / [m]inor:",
            b"One-line summary:",
            b"Run the component coverage gap check? [y/N]:",
            b"Run tooling unit tests (test_build_index, etc.)? [y/N]:",
            b"Commit subject",
            b"Commit body (optional):",
            b"Install prefix",
            b"Type 'yes' to confirm:",
            b"Push dev? [y/N]:",
        )
        sent_for_pos = 0
        try:
            while True:
                rlist, _, _ = select.select([master_fd], [], [], 10.0)
                if not rlist:
                    break
                try:
                    chunk = os.read(master_fd, 4096)
                except OSError:
                    break
                if not chunk:
                    break
                output.extend(chunk)
                tail = bytes(output[sent_for_pos:])
                if feed and any(p in tail for p in prompts):
                    line = feed.pop(0) + "\n"
                    os.write(master_fd, line.encode("utf-8"))
                    sent_for_pos = len(output)
        finally:
            os.close(master_fd)
        rc = proc.wait(timeout=15)
        return rc, output.decode("utf-8", errors="replace")

    def test_refuses_without_terminal_off_dev_or_during_rebase(self):
        root, env = self.make_fixture()
        res = subprocess.run(
            [sys.executable, str(DEV_SCRIPT), "--root", str(root)],
            cwd=root,
            env=env,
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("stdin and stdout must be terminals", res.stderr)
        self.assertIn("Nothing was committed.", res.stderr)

        self.git(root, "checkout", "-qb", "feature")
        rc, out = self.run_dev_pty(root, env, [])
        self.assertNotEqual(rc, 0)
        self.assertIn("must be on branch 'dev'", out)

        self.git(root, "checkout", "-q", "dev")
        rebase_dir = root / ".git" / "rebase-merge"
        rebase_dir.mkdir()
        rc, out = self.run_dev_pty(root, env, [])
        self.assertNotEqual(rc, 0)
        self.assertIn("rebase in progress", out)
        rebase_dir.rmdir()

    def test_collect_groups_lanes_filters_generated_and_excludes_claimed_paths(self):
        root, env = self.make_fixture()
        claim_env = {
            **env,
            "TAM_WORK_OWNER": "claude",
            "TAM_WORK_SESSION": "other-session-1",
        }
        subprocess.run(
            ["tam-work", "begin", "--scope", "src/tam.c", "--note", "agent work"],
            cwd=root,
            env=claim_env,
            check=True,
            capture_output=True,
        )

        # Edit corpus, command (one claimed, one unclaimed), other, and generated paths
        (root / "knowledge" / "use" / "index.html").write_text(
            sample_page("Using", "use", "index.html").replace("Using summary", "Updated using"),
            encoding="utf-8",
        )
        (root / "src" / "tam.c").write_text("int main(void) { return 1; }\n", encoding="utf-8")
        (root / "src" / "helper.c").write_text("int helper(void) { return 0; }\n", encoding="utf-8")
        (root / "README").write_text("# tam updated\n", encoding="utf-8")
        (root / "knowledge" / "index.tsv").write_text("dirty generated\n", encoding="utf-8")
        (root / "knowledge" / "coverage.json").write_text("{}\n", encoding="utf-8")
        (root / "knowledge" / "component-coverage.json").write_text("{}\n", encoding="utf-8")
        (root / "knowledge" / "index.skills.tsv").write_text("path\tskills\n", encoding="utf-8")
        (root / "knowledge" / ".build_id").write_text("dirty-id\n", encoding="utf-8")
        (root / "build").mkdir(exist_ok=True)
        (root / "build" / "tam").write_text("binary", encoding="utf-8")
        (root / "tools" / "__pycache__").mkdir(exist_ok=True)
        (root / "tools" / "__pycache__" / "x.pyc").write_bytes(b"123")

        res = subprocess.run(
            [sys.executable, str(DEV_SCRIPT), "--root", str(root), "--dry-run"],
            cwd=root,
            env=env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn("Corpus (knowledge/):\n  knowledge/use/index.html", res.stdout)
        self.assertIn("Command (src/):\n  src/helper.c (untracked)", res.stdout)
        self.assertIn("Other:\n  README", res.stdout)
        self.assertIn("Excluded paths (claimed by another session):", res.stdout)
        self.assertIn("src/tam.c", res.stdout)
        self.assertIn("owner claude", res.stdout)
        self.assertNotIn("knowledge/index.tsv", res.stdout)
        self.assertNotIn("knowledge/coverage.json", res.stdout)
        self.assertNotIn("knowledge/component-coverage.json", res.stdout)
        self.assertNotIn("knowledge/index.skills.tsv", res.stdout)
        self.assertNotIn("knowledge/.build_id", res.stdout)
        self.assertNotIn("build/tam", res.stdout)
        self.assertNotIn("__pycache__", res.stdout)
        self.assertIn("Corpus version: 0.33.6 -> 0.33.7 (patch, default) or 0.34.0 (minor)", res.stdout)
        self.assertIn("Command version: 0.32.0 -> 0.32.1 (patch, default) or 0.33.0 (minor)", res.stdout)

    def test_version_replacements_apply_exactly_once_and_fail_loudly_on_mismatch(self):
        root, _ = self.make_fixture()
        dev_mod.apply_corpus_version_edits(
            root, "0.33.6", "0.33.7", "Clarify using index", "2026-10-20"
        )
        self.assertEqual((root / "knowledge" / "version").read_text().strip(), "0.33.7")
        roadmap = (root / "ROADMAP.md").read_text()
        self.assertIn("**Current Corpus Version:** `0.33.7`.", roadmap)
        self.assertIn("| `dev` | 0.32.0 / 0.33.7 |", roadmap)
        self.assertIn(
            "| **0.33.7 corpus** | Clarify using index | Done (2026-10-20) | Clarify using index |",
            roadmap,
        )

        dev_mod.apply_command_version_edits(
            root, "0.32.0", "0.33.0", "minor", "Add helper command", "2026-10-20"
        )
        self.assertIn('"0.33.0"', (root / "src" / "version.h").read_text())
        self.assertIn("^tam command 0.33.0", (root / "tests" / "run.sh").read_text())
        roadmap = (root / "ROADMAP.md").read_text()
        self.assertIn("**Current Command Version:** `0.33.0`.", roadmap)
        self.assertIn("| `dev` | 0.33.0 / 0.33.7 |", roadmap)
        self.assertIn(
            "| **0.33.0 command** | Add helper command | Done (2026-10-20) | Add helper command |",
            roadmap,
        )
        dev_md = (root / "docs" / "plans" / "development.md").read_text()
        self.assertIn(
            "- **2026-10-20:** Command 0.33.0 (minor): Add helper command",
            dev_md,
        )

        # Calling again with old version fails loudly because the pattern no longer matches
        with self.assertRaises(dev_mod.DevError):
            dev_mod.apply_corpus_version_edits(
                root, "0.33.6", "0.33.8", "Duplicate bump", "2026-10-20"
            )
        with self.assertRaises(dev_mod.DevError):
            dev_mod.apply_command_version_edits(
                root, "0.32.0", "0.33.1", "patch", "Duplicate bump", "2026-10-20"
            )

    def test_history_rows_append_to_the_delivered_history_table(self):
        root, _ = self.make_fixture()
        dev_mod.apply_corpus_version_edits(
            root, "0.33.6", "0.33.7", "Clarify using index", "2026-10-20"
        )
        dev_mod.apply_command_version_edits(
            root, "0.32.0", "0.32.1", "patch", "Fix helper", "2026-10-20"
        )
        roadmap = (root / "ROADMAP.md").read_text()
        history = roadmap.split("## 3. Delivered history", 1)[1].split("## 4.", 1)[0]
        rows = [line for line in history.splitlines() if line.startswith("| **")]
        self.assertEqual(
            rows[-2:],
            [
                "| **0.33.7 corpus** | Clarify using index | Done (2026-10-20) | Clarify using index |",
                "| **0.32.1 command** | Fix helper | Done (2026-10-20) | Fix helper |",
            ],
        )
        self.assertNotIn("0.33.7 corpus", roadmap.split("## 3. Delivered history", 1)[0])
        self.assertNotIn("0.33.7 corpus", roadmap.split("## 4.", 1)[1])
        self.assertIn("\n| **0.32.1 command** | Fix helper | Done (2026-10-20) | Fix helper |\n\n## 4.", roadmap)

    def test_history_rows_append_after_last_version_row_in_phases_roadmap(self):
        root, _ = self.make_fixture()
        roadmap_path = root / "ROADMAP.md"
        roadmap_path.write_text(
            """# tam roadmap

- **Current version:** command `0.32.0` / corpus `0.33.6` (branch `dev`)
- **Current Command Version:** `0.32.0`.
- **Current Corpus Version:** `0.33.6`.

| Branch | Command / corpus | Meaning |
| --- | --- | --- |
| `dev` | 0.32.0 / 0.33.6 | Newest source; installed only in the developer's `~/.local` prefix. |

## Phases and milestones

### Phase P3: Subject library (0.57-0.72 / 0.90-0.140)

| Version | Milestone | Status |
| --- | --- | --- |
| **0.33.6 corpus** | Guide root index wording | Done (2026-10-20) |

### Phase P4: Future horizons (0.73+ / 0.142+)

| Version | Milestone | Status |
| --- | --- | --- |
| **TBD** | Follow-up plans | Deferred |
| **TBD** | Installer execution | Deferred |

## How a milestone is done

Milestones pass checks.
""",
            encoding="utf-8",
        )
        dev_mod.apply_corpus_version_edits(
            root, "0.33.6", "0.33.7", "Clarify using index", "2026-10-20"
        )
        roadmap = roadmap_path.read_text()
        self.assertIn(
            "| **0.33.7 corpus** | Clarify using index | Done (2026-10-20) | Clarify using index |",
            roadmap,
        )
        # The delivered row joins the delivered phase table, ahead of P4 and its TBD rows.
        p3_table = roadmap.split("### Phase P3", 1)[1].split("### Phase P4", 1)[0]
        self.assertIn("| **0.33.7 corpus** |", p3_table)
        p4_table = roadmap.split("### Phase P4", 1)[1].split("## How a milestone is done", 1)[0]
        self.assertNotIn("0.33.7 corpus", p4_table)

    def test_index_paths_cover_all_makefile_index_outputs(self):
        # The Makefile's INDEX (used by install's check-clean-tree) and
        # dev.py's INDEX_PATHS (polled by the index follow-up commit) must
        # name the same generated outputs; when 0.137.0 added the derived
        # search/anchors indexes to the Makefile only, make dev left them
        # uncommitted and install-corpus refused the dirty tree.
        makefile = (Path(DEV_SCRIPT).parents[1] / "Makefile").read_text()
        chunks = []
        for line in makefile.splitlines():
            if not chunks:
                m = re.match(r"^INDEX\s*:?=\s*(.*)$", line)
                if m:
                    chunks.append(m.group(1))
            elif chunks[-1].rstrip().endswith("\\"):
                chunks[-1] = chunks[-1].rstrip()[:-1] + line
            else:
                break
        self.assertTrue(chunks, "Makefile INDEX definition not found")
        make_outputs = set(" ".join(chunks).split())
        self.assertEqual(
            set(dev_mod.INDEX_PATHS), make_outputs,
            "dev.py INDEX_PATHS drifted from the Makefile INDEX outputs",
        )
        self.assertTrue(
            set(dev_mod.INDEX_PATHS) <= set(dev_mod.GENERATED_EXACT),
            "every step-7 index path must also classify as generated, never edit",
        )

    def test_version_bump_fails_loudly_without_a_delivered_history_table(self):
        root, _ = self.make_fixture()
        roadmap_path = root / "ROADMAP.md"
        roadmap_path.write_text(
            roadmap_path.read_text().replace("## 3. Delivered history", "## 3. Shipped"),
            encoding="utf-8",
        )
        before = {rel: (root / rel).read_text() for rel in ("knowledge/version", "ROADMAP.md")}
        with self.assertRaisesRegex(dev_mod.DevError, "Delivered history"):
            dev_mod.apply_corpus_version_edits(
                root, "0.33.6", "0.33.7", "Clarify using index", "2026-10-20"
            )
        for rel, text in before.items():
            self.assertEqual((root / rel).read_text(), text, rel)

    def test_already_bumped_rerun_adds_a_missing_history_row(self):
        root, _ = self.make_fixture()
        # An older dev.py bumped the version copies but wrote no history row.
        (root / "knowledge" / "version").write_text("0.33.7\n", encoding="utf-8")
        roadmap_path = root / "ROADMAP.md"
        roadmap_path.write_text(
            roadmap_path.read_text()
            .replace("**Current Corpus Version:** `0.33.6`.", "**Current Corpus Version:** `0.33.7`.")
            .replace("| `dev` | 0.32.0 / 0.33.6 |", "| `dev` | 0.32.0 / 0.33.7 |"),
            encoding="utf-8",
        )
        changes = {
            "paths": ["knowledge/use/index.html", "knowledge/version", "ROADMAP.md"],
            "corpus": ["knowledge/use/index.html", "knowledge/version"],
            "command": [],
            "other": ["ROADMAP.md"],
            "untracked": [],
        }
        with patch("builtins.input", return_value="Refine using guide"), \
                patch.object(dev_mod, "step_claim"), \
                redirect_stdout(io.StringIO()) as out:
            result = dev_mod.step_versions(root, changes, {}, today="2026-10-21")
        self.assertEqual(result["corpus_version"], "0.33.7")
        self.assertIn("Added the missing ROADMAP history row for corpus 0.33.7.", out.getvalue())
        roadmap = roadmap_path.read_text()
        self.assertEqual(
            roadmap.count("| **0.33.7 corpus** | Refine using guide | Done (2026-10-21) |"), 1
        )
        # A second rerun finds the row and leaves ROADMAP.md alone.
        with patch("builtins.input", return_value="Unused"), \
                patch.object(dev_mod, "step_claim"), \
                redirect_stdout(io.StringIO()):
            dev_mod.step_versions(root, changes, {}, today="2026-10-22")
        self.assertEqual(roadmap_path.read_text(), roadmap)

    def test_version_bump_writes_nothing_when_a_later_copy_has_drifted(self):
        root, _ = self.make_fixture()
        roadmap_path = root / "ROADMAP.md"
        roadmap_path.write_text(
            roadmap_path.read_text().replace(
                "| `dev` | 0.32.0 / 0.33.6 |", "| `dev` | 0.32.0 / 0.33.5 |"
            ),
            encoding="utf-8",
        )
        before = {
            rel: (root / rel).read_text()
            for rel in ("knowledge/version", "ROADMAP.md", "src/version.h", "tests/run.sh")
        }
        with self.assertRaisesRegex(dev_mod.DevError, "no version file was changed"):
            dev_mod.apply_corpus_version_edits(
                root, "0.33.6", "0.33.7", "Clarify using index", "2026-10-20"
            )
        for rel, text in before.items():
            self.assertEqual((root / rel).read_text(), text, rel)

    def test_combined_bump_writes_nothing_when_the_command_copy_has_drifted(self):
        root, _ = self.make_fixture()
        run_sh = root / "tests" / "run.sh"
        run_sh.write_text(
            run_sh.read_text().replace("^tam command 0.32.0", "^tam command 0.31.9"),
            encoding="utf-8",
        )
        before = {
            rel: (root / rel).read_text()
            for rel in ("knowledge/version", "ROADMAP.md", "src/version.h", "tests/run.sh")
        }
        texts = {}
        dev_mod.apply_corpus_version_edits(
            root, "0.33.6", "0.33.7", "Clarify using index", "2026-10-20", texts
        )
        with self.assertRaises(dev_mod.DevError):
            dev_mod.apply_command_version_edits(
                root, "0.32.0", "0.32.1", "patch", "Fix helper", "2026-10-20", texts
            )
        for rel, text in before.items():
            self.assertEqual((root / rel).read_text(), text, rel)

    def test_combined_bump_stages_both_lanes_before_writing(self):
        root, _ = self.make_fixture()
        texts = {}
        dev_mod.apply_corpus_version_edits(
            root, "0.33.6", "0.33.7", "Clarify using index", "2026-10-20", texts
        )
        dev_mod.apply_command_version_edits(
            root, "0.32.0", "0.33.0", "minor", "Add helper command", "2026-10-20", texts
        )
        self.assertEqual((root / "knowledge" / "version").read_text().strip(), "0.33.6")
        dev_mod.write_staged(texts)
        self.assertEqual((root / "knowledge" / "version").read_text().strip(), "0.33.7")
        roadmap = (root / "ROADMAP.md").read_text()
        self.assertIn("| `dev` | 0.33.0 / 0.33.7 |", roadmap)
        self.assertIn('"0.33.0"', (root / "src" / "version.h").read_text())

    def test_failed_test_keeps_version_bump_and_rerun_detects_already_bumped(self):
        root, env = self.make_fixture()
        page_path = root / "knowledge" / "use" / "index.html"
        page_path.write_text(
            page_path.read_text().replace("Using summary", "Updated summary"),
            encoding="utf-8",
        )
        (root / "fail_test").write_text("fail\n", encoding="utf-8")

        # First run: test fails in step 5; nothing committed, version edits stay
        rc, out = self.run_dev_pty(
            root,
            env,
            ["c", "p", "Refine using guide", "", ""],
        )
        self.assertNotEqual(rc, 0)
        self.assertIn("failed", out)
        self.assertIn("Nothing was committed.", out)
        self.assertEqual((root / "knowledge" / "version").read_text().strip(), "0.33.7")

        # Claim must have been released on failure
        claims = json.loads(
            subprocess.run(
                ["tam-work", "status", "--json", "--repo", "tam-bud"],
                cwd=root,
                env=env,
                capture_output=True,
                text=True,
                check=True,
            ).stdout
        )
        self.assertEqual(claims, [])

        # Fix test failure and rerun: step 4 detects "already bumped to 0.33.7"
        (root / "fail_test").unlink()
        rc2, out2 = self.run_dev_pty(
            root,
            env,
            ["c", "", "", "", "", "", "y"],
        )
        self.assertEqual(rc2, 0, out2)
        self.assertIn("Corpus: already bumped to 0.33.7", out2)
        self.assertIn("Skipping the component coverage gap check for this run.", out2)
        self.assertIn("Skipping tooling unit tests for this corpus-only run.", out2)
        self.assertEqual(
            (root / "build" / "coverage_choice").read_text().strip(), "skip"
        )
        self.assertEqual(
            (root / "build" / "unit_tests_choice").read_text().strip(), "skip"
        )
        self.assertIn("fixture tests ok", out2)
        self.assertIn("Refresh corpus index revisions after", out2)
        self.assertIn("Pushed dev to origin.", out2)

        log_subjects = self.git(root, "log", "-n", "2", "--format=%s").splitlines()
        self.assertTrue(log_subjects[0].startswith("Refresh corpus index revisions after "))
        self.assertEqual(log_subjects[1], "Refine using guide; corpus 0.33.7")

    def test_install_prefix_guards_and_upstream_ahead_push_skip(self):
        root, env = self.make_fixture()
        page_path = root / "knowledge" / "use" / "index.html"
        page_path.write_text(
            page_path.read_text().replace("Using summary", "Another update"),
            encoding="utf-8",
        )

        # Advance origin/dev from a second clone so upstream is ahead
        other_clone = root.parent / "other-clone"
        subprocess.run(["git", "clone", "-q", "-b", "dev", str(root.parent / "origin.git"), str(other_clone)], check=True)
        (other_clone / "README").write_text("# upstream change\n", encoding="utf-8")
        self.git(other_clone, "add", "README")
        self.git(other_clone, "commit", "-qm", "Upstream commit")
        self.git(other_clone, "push", "-q", "origin", "dev")

        # Try /usr/local prefix -> refused after commit, reporting what WAS committed
        rc, out = self.run_dev_pty(
            root,
            env,
            ["c", "p", "Test prefix guard", "", "", "", "", "/usr/local"],
        )
        self.assertNotEqual(rc, 0)
        self.assertIn("refusing to install to /usr/local", out)
        self.assertIn("Committed before failure:", out)

        # Now edit again and install to a custom prefix (requiring 'yes'), verifying upstream push skip
        page_path.write_text(
            page_path.read_text().replace("Another update", "Third update"),
            encoding="utf-8",
        )
        custom_prefix = root.parent / "custom-prefix"
        (custom_prefix / "bin").mkdir(parents=True)
        shutil.copy(Path(env["HOME"]) / ".local/bin/tam", custom_prefix / "bin/tam")
        custom_env = {
            **env,
            "PATH": f"{custom_prefix / 'bin'}:{env['PATH']}",
        }
        rc2, out2 = self.run_dev_pty(
            root,
            custom_env,
            ["c", "p", "Custom prefix install", "y", "", "", "", str(custom_prefix), "yes"],
        )
        self.assertEqual(rc2, 0, out2)
        self.assertEqual(
            (root / "build" / "coverage_choice").read_text().strip(), "run"
        )
        self.assertIn("Upstream has commits not in HEAD; not pushing:", out2)
        self.assertIn("Push state: not pushed (upstream has new commits)", out2)

    def test_run_make_stream(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            makefile = root / "Makefile"
            makefile.write_text("hello:\n\t@echo line 1\n\t@echo line 2\n", encoding="utf-8")

            # Without stream: stdout is captured, nothing written to sys.stdout
            out_buf = io.StringIO()
            with patch("sys.stdout", out_buf):
                res = dev_mod.run_make(root, "hello", stream=False)
            self.assertEqual(res.returncode, 0)
            self.assertEqual(res.stdout, "line 1\nline 2\n")
            self.assertEqual(out_buf.getvalue(), "")

            # With stream: stdout is captured AND written to sys.stdout
            out_buf = io.StringIO()
            with patch("sys.stdout", out_buf):
                res = dev_mod.run_make(root, "hello", stream=True)
            self.assertEqual(res.returncode, 0)
            self.assertEqual(res.stdout, "line 1\nline 2\n")
            self.assertEqual(out_buf.getvalue(), "line 1\nline 2\n")

    def test_step_install_lane_targeting(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            fake_bin = root / "bin"
            fake_bin.mkdir(parents=True)
            fake_tam = fake_bin / "tam"
            fake_tam.write_text("#!/bin/sh\necho 'tam command 0.52.1'\n", encoding="utf-8")
            fake_tam.chmod(0o755)

            calls = []
            def fake_run_make(_root, *args, **kwargs):
                calls.append((args, kwargs))
                return subprocess.CompletedProcess(
                    args=["make", *args], returncode=0, stdout="", stderr=None
                )

            corpus_changes = {
                "paths": ["knowledge/welcome.html"],
                "corpus": ["knowledge/welcome.html"],
                "command": [],
                "other": ["ROADMAP.md"],
            }
            command_changes = {
                "paths": ["src/pager.c"],
                "corpus": [],
                "command": ["src/pager.c"],
                "other": [],
            }

            with patch.object(dev_mod, "run_make", side_effect=fake_run_make), \
                 patch("builtins.input", side_effect=[str(root), "yes", str(root), "yes"]), \
                 patch("subprocess.run") as mock_subproc:
                mock_subproc.return_value = subprocess.CompletedProcess(
                    args=[], returncode=0, stdout=f"tam is {fake_tam}\ntam command 0.52.1\n", stderr=""
                )

                # Corpus-only changes: should not run 'command', should target 'install-corpus'
                dev_mod.step_install(root, changes=corpus_changes)
                self.assertFalse(any("command" in c[0] for c in calls))
                self.assertTrue(any("install-corpus" in c[0] for c in calls))

                # Command changes: should run 'command', should target 'install'
                calls.clear()
                dev_mod.step_install(root, changes=command_changes)
                self.assertTrue(any("command" in c[0] for c in calls))
                self.assertTrue(any("install-full" in c[0] for c in calls))
                self.assertFalse(any("install-corpus" in c[0] for c in calls))

    def test_coverage_gap_check_prompt(self):
        # A plain Enter and an explicit no skip the check; yes runs it; an
        # unrecognized answer is re-asked.
        with patch("builtins.input", return_value=""):
            self.assertFalse(dev_mod.prompt_coverage_gap_check())
        with patch("builtins.input", return_value="N"):
            self.assertFalse(dev_mod.prompt_coverage_gap_check())
        with patch("builtins.input", side_effect=["what", "y"]):
            self.assertTrue(dev_mod.prompt_coverage_gap_check())

    def test_unit_tests_prompt(self):
        with patch("builtins.input", return_value=""):
            self.assertFalse(dev_mod.prompt_unit_tests())
        with patch("builtins.input", return_value="n"):
            self.assertFalse(dev_mod.prompt_unit_tests())
        with patch("builtins.input", side_effect=["invalid", "y"]):
            self.assertTrue(dev_mod.prompt_unit_tests())

    def test_step_build_and_test_passes_the_coverage_choice_to_make(self):
        root, _ = self.make_fixture()
        changes = {"corpus": [], "command": [], "other": []}
        completed = subprocess.CompletedProcess(args=(), returncode=0, stdout="", stderr=None)
        with patch("builtins.input", return_value="n"), \
                patch.object(dev_mod, "run_make", return_value=completed) as run_mock, \
                redirect_stdout(io.StringIO()):
            dev_mod.step_build_and_test(root, changes)
        run_mock.assert_called_once_with(root, "test", "SKIP_COVERAGE_CHECK=1", stream=True)
        with patch("builtins.input", return_value="y"), \
                patch.object(dev_mod, "run_make", return_value=completed) as run_mock, \
                redirect_stdout(io.StringIO()):
            dev_mod.step_build_and_test(root, changes)
        run_mock.assert_called_once_with(root, "test", stream=True)

    def test_step_build_and_test_corpus_only_lane_targeting(self):
        root, _ = self.make_fixture()
        changes = {
            "corpus": ["knowledge/shell/pipelines.html", "knowledge/version"],
            "command": [],
            "other": ["ROADMAP.md"],
        }
        completed = subprocess.CompletedProcess(args=(), returncode=0, stdout="", stderr=None)
        # Default: both prompts answered 'n' (or Enter) -> corpus-and-test with both skips
        with patch("builtins.input", side_effect=["n", "n"]), \
                patch.object(dev_mod, "run_make", return_value=completed) as run_mock, \
                redirect_stdout(io.StringIO()):
            dev_mod.step_build_and_test(root, changes)
        self.assertEqual(run_mock.call_args_list, [
            call(root, "corpus-check", "SKIP_COVERAGE_CHECK=1", "SKIP_UNIT_TESTS=1", stream=True),
            call(root, "check-repo", stream=True)])

        # Unit tests explicitly requested ('y')
        with patch("builtins.input", side_effect=["n", "y"]), \
                patch.object(dev_mod, "run_make", return_value=completed) as run_mock, \
                redirect_stdout(io.StringIO()):
            dev_mod.step_build_and_test(root, changes)
        self.assertEqual(run_mock.call_args_list, [
            call(root, "corpus-check", "SKIP_COVERAGE_CHECK=1", stream=True),
            call(root, "corpus-tool-tests", stream=True), call(root, "check-repo", stream=True)])

    def test_component_coverage_is_index_companion_output(self):
        self.assertIn("knowledge/component-coverage.json", dev_mod.GENERATED_EXACT)
        self.assertIn("knowledge/component-coverage.json", dev_mod.INDEX_PATHS)
        self.assertTrue(dev_mod.is_generated_path("knowledge/component-coverage.json"))


class FailureExplanationTest(unittest.TestCase):
    PAGE_CHANGES = {
        "corpus": ["knowledge/index.html", "knowledge/version"],
        "command": [],
        "other": ["ROADMAP.md"],
    }
    COMMAND_TEST_OUTPUT = (
        "cc -o build/tam src/tam.c\n"
        "python3 tools/build-index.py\n"
        "tests/run.sh /work/tam/build/tam\n"
        "ok - show subcommand\n"
        "AssertionError: expected info:dir, got learn/documentation.html\n"
        "FAIL: interactive pager link navigation failed\n"
        "make: *** [Makefile:115: test] Error 1\n"
    )
    PAGE_CHECK_OUTPUT = (
        "tests/run.sh /work/tam/build/tam\n"
        "All tam command tests passed.\n"
        "python3 tools/lint-corpus.py\n"
        "knowledge/use/index.html:12: unclosed <li>\n"
        "make: *** [Makefile:118: test] Error 1\n"
    )

    def test_page_only_change_failing_a_command_test_points_to_an_agent(self):
        lines = dev_mod.explain_test_failure(self.COMMAND_TEST_OUTPUT, self.PAGE_CHANGES)
        text = "\n".join(lines)
        self.assertEqual(lines[0], "FAIL: interactive pager link navigation failed")
        self.assertIn("Failing check: tests/run.sh /work/tam/build/tam", text)
        self.assertIn("Your pages are probably fine. Ask an agent", text)

    def test_page_check_failure_asks_for_a_page_fix(self):
        lines = dev_mod.explain_test_failure(self.PAGE_CHECK_OUTPUT, self.PAGE_CHANGES)
        text = "\n".join(lines)
        self.assertIn("Failing check: python3 tools/lint-corpus.py", text)
        self.assertIn("Fix the page it names", text)
        self.assertNotIn("Ask an agent", text)

    def test_timed_corpus_pipeline_failure_is_a_page_check(self):
        output = (
            "==> [start] Corpus checks: python3 tools/corpus_pipeline.py check\n"
            "corpus: Error: terminal/shell/index.html: learner anatomy: missing worked example\n"
            "==> [failed (1)]  Corpus checks (0.32s)\n"
            "make: *** [Makefile:150: corpus-check] Error 1\n"
        )
        lines = dev_mod.explain_test_failure(output, self.PAGE_CHANGES)
        self.assertEqual(lines, [
            "Failing check: python3 tools/corpus_pipeline.py check",
            "This check reads the pages. Fix the page it names, then run make dev again.",
        ])

    def test_command_change_only_names_the_check(self):
        changes = {"corpus": [], "command": ["src/pager.c"], "other": []}
        lines = dev_mod.explain_test_failure(self.COMMAND_TEST_OUTPUT, changes)
        text = "\n".join(lines)
        self.assertIn("Failing check: tests/run.sh", text)
        self.assertNotIn("Ask an agent", text)
        self.assertNotIn("Fix the page", text)

    def test_build_failure_before_tests(self):
        output = "cc -o build/tam src/tam.c\nsrc/tam.c:1: error\nmake: *** [Makefile:90: build/tam] Error 1\n"
        lines = dev_mod.explain_test_failure(output, self.PAGE_CHANGES)
        self.assertIn("The build failed before the tests ran.", lines)
        self.assertIn("Ask an agent", "\n".join(lines))


if __name__ == "__main__":
    unittest.main()
