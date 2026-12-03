"""Tests for tools/lint-corpus.py, run on small fixture trees."""

import importlib.util
import io
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

LINT = Path(__file__).resolve().parent.parent / "tools" / "lint-corpus.py"
spec = importlib.util.spec_from_file_location("lint_corpus", str(LINT))
lint_mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lint_mod)

class LintResult:
    def __init__(self, stdout, stderr, returncode):
        self.stdout = stdout
        self.stderr = stderr
        self.returncode = returncode

RENDER_C = """static const struct { const char *name; unsigned cp; } entities[] = {
    {"amp", '&'}, {"lt", '<'}, {"gt", '>'}, {"rarr", 0x2192},
    {NULL, 0}
};
"""
TAM_C = """if (strcmp(arg, "show") == 0) {
if (strcmp(arg, "install") == 0) {
"""
INSTALL_C = """if (strcmp(sub, "list") == 0) {
    return list();
}
/* padding */
/* padding */
/* padding */
/* padding */
if (strcmp(sub, "plan") == 0) {
    fprintf(stderr, "'plan' is not implemented yet\\n");
}
"""


class LintCorpus(unittest.TestCase):
    """Each case writes one page and checks stdout and exit status exactly."""

    def run_lint(self, page, path="t.html", sources=True, titles=None, mentions=None):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            target = root / "knowledge" / path
            target.parent.mkdir(parents=True)
            target.write_text(page)
            tools = root / "tools"
            if titles is not None or mentions is not None:
                tools.mkdir()
            if titles is not None:
                (tools / "glossary-title-allowlist.tsv").write_text(titles)
            if mentions is not None:
                (tools / "first-mention-terms.tsv").write_text(mentions)
            src = root / "src"
            src.mkdir()
            if sources:
                (src / "render.c").write_text(RENDER_C)
            (src / "tam.c").write_text(TAM_C)
            (src / "install.c").write_text(INSTALL_C)
            buf = io.StringIO()
            err = io.StringIO()
            with redirect_stdout(buf), redirect_stderr(err):
                rc = lint_mod.main(["--root", str(root)])
        return LintResult(buf.getvalue(), err.getvalue(), rc)

    def check(self, page, expected, status, path="t.html"):
        result = self.run_lint(page, path)
        self.assertEqual(result.stdout, "".join(line + "\n" for line in expected))
        self.assertEqual(result.returncode, status)

    def finding(self, rule, message, line=1, page="knowledge/t.html"):
        return f"{page}:{line}: {rule}: {message}"

    def test_heading_prefix_with_inline_markup(self):
        self.check("<h2><em>Beginner</em>: Commands</h2>",
                   [self.finding("LEVEL-PREFIX", "level heading prefixes are generated; remove the hand-typed prefix")], 1)
        self.check("<h2>Beginning commands</h2>", [], 0)

    def test_quiz_requires_summary_and_answer(self):
        self.check('<details class="q open"><p>Answer</p></details>',
                   [self.finding("QUIZ", "details.q requires a summary")], 1)
        self.check('<details class="q"><summary>Question?</summary>  <p> </p></details>',
                   [self.finding("QUIZ", "details.q requires a nonempty answer body")], 1)
        self.check('<details class="q"><summary>Question?</summary><p><em>Answer</em></p></details>', [], 0)
        self.check('<details class="hint"><summary>Hint?</summary></details>', [], 0)

    def test_canonical_meta_tags_are_bounded_when_present(self):
        good = ('<meta name="topic" content="good-id">'
                '<meta name="summary" content="A short summary">')
        self.check(good, [], 0)
        cases = [
            ('<meta name="topic" content="">', "topic meta is not a stable ID slug"),
            ('<meta name="topic" content="Bad_ID">', "topic meta is not a stable ID slug"),
            ('<meta name="summary" content="">', "summary meta is empty"),
            ('<meta name="summary" content="first&#10;second">',
             "summary meta must be one line"),
            ('<meta name="summary" content="' + "x" * 161 + '">',
             "summary meta is 161 characters; maximum is 160"),
        ]
        for tag, message in cases:
            with self.subTest(tag=tag):
                self.check(tag, [self.finding("META", message)], 1)
        self.check("<p>No meta block</p>", [], 0)

    def test_risk_labels_required_for_privileged_commands(self):
        commands = ("sudo true", "pkexec true", "pacman -S example", "pacman -Rns example",
                    "pacman -U example.pkg.tar.zst", "pacman --sync example", "limine-install",
                    "mkinitcpio -P", "efibootmgr -v")
        for command in commands:
            with self.subTest(command=command):
                self.check(f'<pre data-risk="read-only"><code>{command}</code></pre>',
                    [self.finding("RISK", 'privileged, package or boot commands require data-risk="system" or "boot"')], 1)
                for risk in ("system", "boot"):
                    self.check(f'<pre data-risk="{risk}">{command}</pre>', [], 0)
        self.check('<pre>pacman -Q example</pre><p>sudo is a privileged command.</p>', [], 0)
        self.check('<!-- <pre>pkexec true</pre> -->', [], 0)

    # A: entities
    def test_a1_known_and_numeric_entities_pass(self):
        self.check("<p>Fine &amp; dandy &rarr; ok &#8594;</p>", [], 0)

    def test_a2_unknown_entity(self):
        self.check("<p>a &times; b</p>",
                   [self.finding("ENTITY", "entity &times; is not decoded by the renderer")], 1)

    def test_a3_comment_ignored(self):
        self.check("<!-- &times; -->", [], 0)

    # B: LaTeX
    def test_b1_dollar_math(self):
        self.check(r"<p>$2 \times 3$</p>", [self.finding("LATEX", "LaTeX is not rendered")], 1)

    def test_b2_pre_ignored(self):
        self.check(r'<pre>echo "$A\n$B"</pre>', [], 0)

    def test_b3_prices_pass(self):
        self.check("<p>costs $5 and $6</p>", [], 0)

    def test_b4_bare_command(self):
        self.check(r"<p>x \approx y</p>", [self.finding("LATEX", "LaTeX is not rendered")], 1)

    # C: private references
    def test_c1_generic_homes_pass(self):
        self.check("<p>/home/alex/src and /home/user/x</p>", [], 0)

    def test_c2_other_home(self):
        self.check("<p>/home/bob/src</p>",
                   [self.finding("PRIVATE", "private reference: /home/bob")], 1)

    def test_c3_private_repository(self):
        self.check("<p>see config-fred-tamlinux</p>",
                   [self.finding("PRIVATE", "private reference: config-fred-tamlinux")], 1)

    def test_c3b_tamlinux_private_repository(self):
        self.check("<p>see tamlinux-private</p>",
                   [self.finding("PRIVATE", "private reference: tamlinux-private")], 1)

    def test_c4_public_repository_passes(self):
        self.check("<p>ecosystem-fred-tamlinux registry</p>", [], 0)

    def test_c5_uuid(self):
        uuid = "3abd7a9c-1111-2222-3333-444455556666"
        self.check(f"<p>id {uuid}</p>",
                   [self.finding("PRIVATE", f"private reference: {uuid}")], 1)

    # D: internal identifiers
    def test_d1_decision_id(self):
        self.check("<p>Decision D131 says</p>", [self.finding(
            "INTERNAL-ID", "internal identifier D131; state the reasoning instead")], 1)

    def test_d2_virtue_id(self):
        self.check("<p>Virtue V11</p>", [self.finding(
            "INTERNAL-ID", "internal identifier V11; state the reasoning instead")], 1)

    def test_d3_attribute_values_ignored(self):
        self.check('<meta name="keywords" content="v11, D53">', [], 0)

    def test_d4_short_ids_pass(self):
        self.check("<p>ACPI D3 and DDR4</p>", [], 0)

    # E: subcommands
    def test_e1_known_and_hyphenated_pass(self):
        self.check("<p><code>tam show</code> and <code>tam-deploy status</code></p>", [], 0)

    def test_e2_unknown_subcommand(self):
        self.check("<p><code>tam browse</code></p>", [self.finding(
            "SUBCOMMAND", "tam browse is not a tam subcommand")], 1)

    def test_e3_prose_ignored(self):
        self.check("<p>run tam browse in prose</p>", [], 0)

    def test_e4_help_option_passes(self):
        self.check("<pre>tam --help</pre>", [], 0)

    def test_e5_version_output_passes(self):
        self.check("<pre>tam command 0.25.1 (dev abc1234)</pre>", [], 0)

    # F: install verbs
    def test_f1_verb_and_option_pass(self):
        self.check("<p><code>tam install list</code> and <code>tam install --json</code></p>",
                   [], 0)

    def test_f2_unknown_install_verb(self):
        self.check("<p><code>tam install inspect</code></p>", [self.finding(
            "INSTALL-VERB", "tam install inspect is not an install verb")], 1)

    # G: stubs
    def test_g1_stub_written_as_working(self):
        self.check("<p><code>tam install plan</code> computes a plan.</p>", [self.finding(
            "STUB", "tam install plan is not implemented; mark it planned")], 1)

    def test_g2_stub_marked_planned(self):
        self.check("<li><code>tam install plan</code> (planned)</li>", [], 0)

    # H: worktrees
    def test_h1_worktree_elsewhere(self):
        self.check("<p>Use a Git worktree.</p>", [self.finding(
            "WORKTREE", "worktrees are mentioned only in programming/c/toolchains.html")], 1)

    def test_h2_worktree_on_toolchains_page(self):
        self.check("<p>Use a Git worktree.</p>", [], 0, path="programming/c/toolchains.html")

    # H2: SUPER as desktop modifier (D217)
    def test_h3_super_chord_elsewhere(self):
        self.check("<p>Press SUPER + K.</p>", [self.finding(
            "SUPER-MOD",
            "call the desktop modifier Meta (D217); SUPER only in meta-key history")], 1)

    def test_h4_super_allowed_on_meta_key_page(self):
        self.check("<p>Tiling WMs adopted <code>SUPER</code>.</p>", [], 0,
                   path="desktop/meta-key.html")

    def test_h5_meta_chord_ok(self):
        self.check("<p>Press Meta + K.</p>", [], 0)

    # I: ordering and errors
    def test_i1_findings_sorted_by_line(self):
        self.check("<p>a &times; b</p>\n<p>/home/bob</p>", [
            self.finding("ENTITY", "entity &times; is not decoded by the renderer"),
            self.finding("PRIVATE", "private reference: /home/bob", line=2)], 1)

    def test_i2_missing_source(self):
        result = self.run_lint("<p>x</p>", sources=False)
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.returncode, 2)
        self.assertIn("src/render.c", result.stderr)

    # J: glossary titles
    def test_j1_bare_acronym_title_flagged(self):
        self.check("<title>SHA-256</title>",
                   [self.finding("GLOSSARY-TITLE",
                                 'bare acronym title "SHA-256"; write "ACRONYM (Meaning)" '
                                 "or allowlist it in tools/glossary-title-allowlist.tsv",
                                 page="knowledge/glossary/s/sha-256.html")], 1,
                   path="glossary/s/sha-256.html")

    def test_j2_expanded_title_passes(self):
        self.check("<title>SHA-256 (Secure Hash Algorithm 256-bit)</title>", [], 0,
                   path="glossary/s/sha-256.html")

    def test_j3_allowlisted_title_passes(self):
        result = self.run_lint("<title>BLAKE2</title>", path="glossary/b/blake2.html",
                               titles="BLAKE2\thash function name\n")
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.returncode, 0)

    def test_j4_title_check_ignores_other_pages(self):
        self.check("<title>SHA-256</title>", [], 0)
        self.check("<title>SHA-256</title>", [], 0, path="glossary/s/index.html")

    # K: curated first mentions
    def test_k1_unlinked_first_mention_flagged(self):
        result = self.run_lint("<p>TTY is old.</p>",
                               mentions="TTY\tglossary/t/tty.html\n")
        self.assertEqual(result.stdout,
                         "knowledge/t.html:1: FIRST-MENTION: "
                         'first "TTY" mention must link to glossary/t/tty.html; '
                         "see tools/first-mention-terms.tsv\n")
        self.assertEqual(result.returncode, 1)

    def test_k2_linked_first_mention_passes(self):
        result = self.run_lint('<p><a href="glossary/t/tty.html">TTY</a> is old.</p>',
                               mentions="TTY\tglossary/t/tty.html\n")
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.returncode, 0)

    def test_k3_code_mention_is_not_prose(self):
        result = self.run_lint("<pre>TTY</pre>",
                               mentions="TTY\tglossary/t/tty.html\n")
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.returncode, 0)

    def test_k4_glossary_and_hub_pages_skipped(self):
        page = "<p>TTY is old.</p>"
        for path in ("glossary/t/tty.html", "desktop/index.html"):
            result = self.run_lint(page, path=path, mentions="TTY\tglossary/t/tty.html\n")
            self.assertEqual(result.stdout, "")
            self.assertEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
