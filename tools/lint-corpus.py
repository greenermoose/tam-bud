#!/usr/bin/env python3
"""Check the knowledge corpus for defects a script can catch.

Usage: lint-corpus.py [--root DIR]

Reads DIR/knowledge/**/*.html and the command sources that define what the
renderer and the command accept (src/render.c, src/html_entities.inc,
src/tam.c, src/install.c).
Prints one finding per line, "knowledge/<page>:<line>: <RULE>: <message>",
sorted by page, line and rule. Exit 0 when clean, 1 with findings, 2 when a
source file is missing or yields nothing. The rules are described in
docs/corpus-authoring.md.
"""

import argparse
import html
from html.parser import HTMLParser
import re
import sys
from pathlib import Path

EXTRA_SUBCOMMANDS = {"help", "--help", "-h", "--version", "-V"}
LATEX_WORDS = r"\\(?:rightarrow|leftarrow|times|approx|text|frac|cdot)\b"
WORKTREE_PAGE = "knowledge/programming/c/toolchains.html"
# Historical Super/SUPER explanation only (D217). Living chords use Meta/META.
SUPER_MOD_PAGES = {
    "knowledge/desktop/navigation/meta-key.html",
    "knowledge/glossary/m/meta.html",
}
SUPER_MOD = re.compile(
    r"(?:\bSUPER\s*\+|\bSUPER\+|\bSuper\s*\+|\bSuper\+|"
    r"\bthe SUPER key\b|\bSUPER key\b|\bthe Super key\b|\bSuper key\b)"
)
BLOCKS = {"p", "li", "dd", "dt", "td", "pre"}
META_TAG = re.compile(r'<meta\b(?:[^>"\'/]|"[^"]*"|\'[^\']*\')*>', re.I)
META_NAME = re.compile(r'(?<![\w-])name\s*=\s*["\']([^"\']*)["\']', re.I)
META_CONTENT = re.compile(r'(?<![\w-])content\s*=\s*["\']([^"\']*)["\']', re.I)
TOPIC_SLUG = re.compile(r"^[a-z0-9][a-z0-9-]*$")
SUMMARY_MAX = 160

TAG = re.compile(r"<(/?)([A-Za-z][A-Za-z0-9]*)(?:[^>\"']|\"[^\"]*\"|'[^']*')*>"
                 r"|<![^>]*>")
TITLE = re.compile(r"<title>(.*?)</title>", re.I | re.S)
# A whole glossary title that is only an acronym, such as "SHA-256" or "X11".
BARE_ACRONYM_TITLE = re.compile(r"^[A-Z][A-Z0-9]{1,9}(?:[./-][A-Z0-9]+)*$")
ANCHOR = re.compile(r"<a\b([^>]*)>(.*?)</a>", re.I | re.S)
HREF = re.compile(r"(?<![\w-])href\s*=\s*[\"']([^\"']*)[\"']", re.I)
OPAQUE = re.compile(r"<(nav|pre|code|script|style)\b[^>]*>.*?</\1\s*>", re.I | re.S)
# Regions audit-glossary.sh excludes from prose: navigation, code, sample
# output, file trees, form fields and the head block.
FIRST_MENTION_SKIP = re.compile(
    r"<(script|style|code|pre|kbd|samp|textarea|nav|title|head|out|file|"
    r"tam-sandbox|tam-fs|tam-init|tam-fallback|dir)\b[^>]*>.*?</\1\s*>",
    re.I | re.S)
COMMENT = re.compile(r"<!--.*?-->", re.S)
ENTITY = re.compile(r"&([A-Za-z][A-Za-z0-9]*);")
HOME = re.compile(r"/home/([A-Za-z0-9_.-]+)")
PRIVATE_NAMES = re.compile(r"tamlinux-private|improvements-fred-tamlinux|config-fred-tamlinux")
UUID = re.compile(r"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b")
DOLLAR = re.compile(r"\$[^$\n]*\\[A-Za-z]+[^$\n]*\$")
BARE_LATEX = re.compile(LATEX_WORDS)
INTERNAL_ID = re.compile(r"\b(?:D[0-9]{2,3}|V[0-9]{2})\b")
# "tam" as a command word: not part of a path or name, and followed by a
# word that starts with a letter or a dash (not a version number).
TAM_WORD = re.compile(r"(?<![\w./~-])tam[ \t]+([A-Za-z][\w-]*|--?[\w-]+)")
INSTALL_WORD = re.compile(r"(?<![\w./~-])tam[ \t]+install[ \t]+([^\s<]+)")
STUB_HINT = re.compile(r"planned|not implemented", re.I)


class SourceError(Exception):
    pass


def read_source(root, rel):
    path = root / rel
    try:
        return path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        raise SourceError(f"{rel}: cannot read source file")


def read_tsv(root, rel):
    path = root / rel
    if not path.is_file():
        return {}
    rows = {}
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        columns = line.split("\t")
        if len(columns) >= 2 and columns[0].strip() and columns[1].strip():
            rows[columns[0].strip()] = columns[1].strip()
    return rows


def load_rules(root):
    # render.c includes the entity table from html_entities.inc (commit 3496cea).
    # Older fixtures keep entities[] in render.c itself, so append the include
    # only when it exists.
    render = read_source(root, "src/render.c")
    entities_inc = root / "src/html_entities.inc"
    if entities_inc.is_file():
        render += "\n" + entities_inc.read_text(encoding="utf-8", errors="replace")
    m = re.search(r"entities\[\]\s*=\s*\{(.*?)\};", render, re.S)
    entities = set(re.findall(r'\{"([A-Za-z0-9]+)"', m.group(1))) if m else set()
    if not entities:
        raise SourceError("src/render.c: no entities[] entries found")

    tam = read_source(root, "src/tam.c")
    subcommands = set(re.findall(r'strcmp\(arg, "([^"]+)"\)', tam))
    if not subcommands:
        raise SourceError("src/tam.c: no subcommands found")
    subcommands |= EXTRA_SUBCOMMANDS

    install = read_source(root, "src/install.c").splitlines()
    verbs, stubs = set(), set()
    for i, line in enumerate(install):
        for verb in re.findall(r'strcmp\(sub, "([^"]+)"\)', line):
            verbs.add(verb)
            if any("not implemented yet" in later for later in install[i + 1:i + 6]):
                stubs.add(verb)
    if not verbs:
        raise SourceError("src/install.c: no install verbs found")
    title_allowlist = set(read_tsv(root, "tools/glossary-title-allowlist.tsv"))
    first_mentions = read_tsv(root, "tools/first-mention-terms.tsv")
    return entities, subcommands, verbs, stubs, title_allowlist, first_mentions


def first_mention_pos(prose, term):
    # First case-sensitive whole-word occurrence, like audit-glossary.sh:
    # letters and digits on either side belong to a longer token.
    pattern = re.compile(r"(?<![A-Za-z0-9])" + re.escape(term) + r"(?![A-Za-z0-9])")
    match = pattern.search(prose)
    return match.start() if match else -1


def normalize_href(href):
    # Corpus links resolve root-relative: "glossary/c/csp.html" from any
    # page. Strip fragments, queries and climbing prefixes before compare.
    target = href.strip().split("#", 1)[0].split("?", 1)[0].lstrip("/")
    while target.startswith("../"):
        target = target[3:]
    return target


class PedagogyParser(HTMLParser):
    """Structural checks keep inline markup and nested folds together."""
    VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input",
            "link", "meta", "param", "source", "track", "wbr"}

    def __init__(self, page):
        super().__init__(convert_charrefs=True)
        self.page, self.stack = page, []

    def handle_starttag(self, tag, attrs):
        if tag in self.VOID:
            return
        node = {"tag": tag, "attrs": dict(attrs), "line": self.getpos()[0],
                "text": [], "body": [], "summary": False}
        for attribute, expected_tag in (("data-doc-source", "a"), ("data-doc-missing", "span")):
            if attribute in node["attrs"] and (tag != expected_tag or node["attrs"][attribute] not in {"info", "tldr", "archwiki"}):
                self.page.add(self.page.starts[node["line"] - 1], "DOC-SOURCE", "invalid documentation availability attribute")
        if tag == "summary" and self.stack and self.stack[-1]["tag"] == "details":
            self.stack[-1]["summary"] = True
        self.stack.append(node)

    def handle_startendtag(self, tag, attrs):
        self.handle_starttag(tag, attrs)
        if tag not in self.VOID:
            self.handle_endtag(tag)

    def handle_data(self, data):
        for i, node in enumerate(self.stack):
            node["text"].append(data)
            if not any(n["tag"] == "summary" for n in self.stack[i + 1:]):
                node["body"].append(data)

    def handle_endtag(self, tag):
        for i in range(len(self.stack) - 1, -1, -1):
            if self.stack[i]["tag"] == tag:
                for node in self.stack[i:]:
                    self.check_node(node)
                del self.stack[i:]
                return

    def check_node(self, node):
        tag, attrs = node["tag"], node["attrs"]
        text = "".join(node["text"])
        offset = self.page.starts[node["line"] - 1]
        if re.fullmatch(r"h[1-6]", tag) and re.match(r"\s*(Novice|Learner|Beginner|Intermediate|Expert)\s*:", text, re.I):
            self.page.add(offset, "LEVEL-PREFIX", "level heading prefixes are generated; remove the hand-typed prefix")
        if tag == "details" and "q" in (attrs.get("class") or "").split():
            if not node["summary"]:
                self.page.add(offset, "QUIZ", "details.q requires a summary")
            if not "".join(node["body"]).strip():
                self.page.add(offset, "QUIZ", "details.q requires a nonempty answer body")
        if tag == "tam-sandbox" and "lesson" in attrs:
            valid_lessons = {"plain", "flags", "options", "switches", "paths",
                             "files", "pipes", "pipelines", "variables",
                             "quoting", "all"}
            if attrs["lesson"] not in valid_lessons:
                self.page.add(offset, "SANDBOX",
                              f"invalid tam-sandbox lesson={attrs['lesson']!r}")
        if tag == "tam-cmd" and not (attrs.get("match") or "").strip():
            self.page.add(offset, "SANDBOX", "tam-cmd requires a nonempty match attribute")
        privileged = re.search(r"(?<![\w./-])(?:sudo|pkexec|limine(?:-[\w-]+)?|mkinitcpio|efibootmgr)\b", text)
        packages = any(re.search(r"(?:^|\s)-(?:[a-zA-Z]*[SRU]|-(?:sync|remove|upgrade)\b)", m.group(1))
                       for m in re.finditer(r"\bpacman\s+([^\n]*)", text))
        if tag == "pre" and (privileged or packages) and attrs.get("data-risk") not in {"system", "boot"}:
            self.page.add(offset, "RISK", "privileged, package or boot commands require data-risk=\"system\" or \"boot\"")

    def finish(self):
        for node in self.stack:
            self.check_node(node)


class Page:
    def __init__(self, rel, text, rules):
        self.rel = rel
        (self.entities, self.subcommands, self.verbs, self.stubs,
         self.title_allowlist, self.first_mentions) = rules
        # Blank comments but keep their newlines, so offsets keep their lines.
        self.text = COMMENT.sub(lambda m: re.sub(r"[^\n]", " ", m.group(0)), text)
        self.starts = [0] + [m.end() for m in re.finditer("\n", self.text)]
        self.findings = []

    def line(self, offset):
        lo, hi = 0, len(self.starts) - 1
        while lo < hi:
            mid = (lo + hi + 1) // 2
            if self.starts[mid] <= offset:
                lo = mid
            else:
                hi = mid - 1
        return lo + 1

    def add(self, offset, rule, message):
        self.findings.append((self.rel, self.line(offset), rule, message))

    def check(self):
        self.check_raw()
        self.check_text()
        self.check_glossary_title()
        self.check_first_mentions()
        parser = PedagogyParser(self)
        parser.feed(self.text)
        parser.finish()
        return self.findings

    def check_raw(self):
        # Only supplied tags are checked: older fixtures may omit the canonical
        # meta block, and the corpus build enforces that every real page has it.
        for m in META_TAG.finditer(self.text):
            tag = m.group(0)
            name_m = META_NAME.search(tag)
            content_m = META_CONTENT.search(tag)
            if not name_m or content_m is None:
                continue
            name = name_m.group(1).lower()
            raw = html.unescape(content_m.group(1))
            value = raw.strip()
            if name == "topic":
                if not TOPIC_SLUG.match(value):
                    self.add(m.start(), "META", "topic meta is not a stable ID slug")
            elif name == "summary":
                if not value:
                    self.add(m.start(), "META", "summary meta is empty")
                elif "\n" in raw or "\r" in raw:
                    self.add(m.start(), "META", "summary meta must be one line")
                elif len(value) > SUMMARY_MAX:
                    self.add(m.start(), "META",
                             f"summary meta is {len(value)} characters; maximum is {SUMMARY_MAX}")
        for m in ENTITY.finditer(self.text):
            if m.group(1) not in self.entities:
                self.add(m.start(), "ENTITY",
                         f"entity &{m.group(1)}; is not decoded by the renderer")
        for m in HOME.finditer(self.text):
            if m.group(1) not in ("alex", "user"):
                self.add(m.start(), "PRIVATE", f"private reference: /home/{m.group(1)}")
        for pattern in (PRIVATE_NAMES, UUID):
            for m in pattern.finditer(self.text):
                self.add(m.start(), "PRIVATE", f"private reference: {m.group(0)}")
        if self.rel != WORKTREE_PAGE:
            for m in re.finditer(r"worktree", self.text, re.I):
                self.add(m.start(), "WORKTREE",
                         "worktrees are mentioned only in programming/c/toolchains.html")
        if self.rel not in SUPER_MOD_PAGES:
            for m in SUPER_MOD.finditer(self.text):
                self.add(m.start(), "SUPER-MOD",
                         "call the desktop modifier Meta (D217); SUPER only in meta-key history")

    def check_text(self):
        pre = code = 0
        blocks = []  # [tag, [(offset, verb), ...], [text pieces]]
        pos = 0
        for m in TAG.finditer(self.text):
            self.text_segment(pos, self.text[pos:m.start()], pre, code, blocks)
            pos = m.end()
            if m.group(2) is None:
                continue
            closing, name = m.group(1) == "/", m.group(2).lower()
            if name == "pre":
                pre += -1 if closing else 1
            elif name == "code":
                code += -1 if closing else 1
            if name in BLOCKS:
                if not closing:
                    blocks.append([name, [], []])
                else:
                    for i in range(len(blocks) - 1, -1, -1):
                        if blocks[i][0] == name:
                            self.close_block(blocks.pop(i))
                            break
            pre, code = max(pre, 0), max(code, 0)
        self.text_segment(pos, self.text[pos:], pre, code, blocks)
        while blocks:
            self.close_block(blocks.pop())

    def text_segment(self, base, text, pre, code, blocks):
        if not text:
            return
        if blocks:
            blocks[-1][2].append(text)
            for m in INSTALL_WORD.finditer(text):
                if m.group(1) in self.stubs:
                    blocks[-1][1].append((base + m.start(), m.group(1)))
        if not pre and not code:
            spans = [(m.start(), m.end()) for m in DOLLAR.finditer(text)]
            for start, _ in spans:
                self.add(base + start, "LATEX", "LaTeX is not rendered")
            for m in BARE_LATEX.finditer(text):
                if not any(s <= m.start() < e for s, e in spans):
                    self.add(base + m.start(), "LATEX", "LaTeX is not rendered")
        if not pre:
            for m in INTERNAL_ID.finditer(text):
                self.add(base + m.start(), "INTERNAL-ID",
                         f"internal identifier {m.group(0)}; state the reasoning instead")
        if pre or code:
            for m in TAM_WORD.finditer(text):
                word = m.group(1)
                if word != "command" and word not in self.subcommands:
                    self.add(base + m.start(), "SUBCOMMAND",
                             f"tam {word} is not a tam subcommand")
            for m in INSTALL_WORD.finditer(text):
                word = m.group(1)
                if not word.startswith("-") and word not in self.verbs:
                    self.add(base + m.start(), "INSTALL-VERB",
                             f"tam install {word} is not an install verb")

    def close_block(self, block):
        _, stubs, pieces = block
        if stubs and not STUB_HINT.search("".join(pieces)):
            for offset, verb in stubs:
                self.add(offset, "STUB",
                         f"tam install {verb} is not implemented; mark it planned")

    def check_glossary_title(self):
        # GLOSSARY-TITLE: a whole-acronym glossary title must read
        # "ACRONYM (Meaning)" unless tools/glossary-title-allowlist.tsv
        # records it as a product, format or standard name.
        parts = self.rel.split("/")
        if len(parts) < 3 or parts[1] != "glossary" or parts[-1] == "index.html":
            return
        match = TITLE.search(self.text)
        if not match:
            return
        title = html.unescape(match.group(1)).strip()
        if BARE_ACRONYM_TITLE.match(title) and title not in self.title_allowlist:
            self.add(match.start(), "GLOSSARY-TITLE",
                     f'bare acronym title "{title}"; write "ACRONYM (Meaning)" '
                     "or allowlist it in tools/glossary-title-allowlist.tsv")

    def check_first_mentions(self):
        # FIRST-MENTION: each curated term's first prose mention on a
        # content page must link to its glossary page. Glossary,
        # bibliography and hub pages are not content pages.
        if not self.first_mentions:
            return
        parts = self.rel.split("/")
        if "glossary" in parts or "bibliography" in parts:
            return
        if parts[-1] == "index.html":
            return
        blanked = FIRST_MENTION_SKIP.sub(
            lambda m: re.sub(r"[^\n]", " ", m.group(0)), self.text)
        links = []
        for match in ANCHOR.finditer(blanked):
            href = HREF.search(match.group(1) or "")
            if href:
                links.append((match.start(), match.end(), href.group(1)))
        prose = TAG.sub(lambda m: re.sub(r"[^\n]", " ", m.group(0)), blanked)
        for term, target in self.first_mentions.items():
            pos = first_mention_pos(prose, term)
            if pos < 0:
                continue
            for start, end, href in links:
                if start <= pos < end and normalize_href(href) == target:
                    break
            else:
                self.add(pos, "FIRST-MENTION",
                         f'first "{term}" mention must link to {target}; '
                         "see tools/first-mention-terms.tsv")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", type=Path,
                        default=Path(__file__).resolve().parent.parent)
    parser.add_argument("pages", nargs="*", type=Path,
                        help="Specific pages to lint (defaults to all knowledge/**/*.html)")
    args = parser.parse_args(argv)
    root = args.root
    try:
        rules = load_rules(root)
    except SourceError as err:
        print(f"lint-corpus: {err}", file=sys.stderr)
        return 2
    knowledge = root / "knowledge"
    if not knowledge.is_dir():
        print("lint-corpus: knowledge/: no corpus directory", file=sys.stderr)
        return 2
    findings = []
    if args.pages:
        target_paths = []
        for p in args.pages:
            resolved = p if p.is_absolute() else (root / p)
            if not resolved.is_file():
                print(f"lint-corpus: {p}: file not found", file=sys.stderr)
                return 2
            target_paths.append(resolved)
    else:
        target_paths = sorted(knowledge.rglob("*.html"))

    for path in target_paths:
        try:
            rel = "knowledge/" + path.relative_to(knowledge).as_posix()
        except ValueError:
            rel = path.as_posix()
        text = path.read_text(encoding="utf-8", errors="replace")
        findings.extend(Page(rel, text, rules).check())
    for rel, line, rule, message in sorted(set(findings)):
        print(f"{rel}:{line}: {rule}: {message}")
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
