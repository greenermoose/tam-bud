#!/usr/bin/env python3
"""update.py: Non-interactive single-command corpus update.

Edit any file under knowledge/ in tam-bud and/or the sibling tam-alot,
then run one command from either checkout:

  make update             # in tam-bud
  make update             # in tam-alot (delegates to tam-bud)

The script takes it from there: preflight, auto version bump (patch by
default, MINOR=1 for a minor bump), full-Guide rebuild and checks,
per-repo commits, development install to PREFIX (default ~/.local),
and push of dev when upstream is clean (NO_PUSH=1 skips the push).

This is the non-interactive counterpart to the interactive
tools/dev.py loop behind `make dev`. Agents and Fred's one-shot runs
use this; the prompting `make dev` flow is unchanged.
"""

import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path, PurePosixPath

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dev


ALOT_REPO = "tam-alot"
BUD_REPO = "tam-bud"


def alot_default(bud_root):
    """Sibling tam-alot checkout next to the tam-bud root, if present."""
    cand = bud_root.parent / ALOT_REPO
    return cand if cand.is_dir() else None


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", help="tam-bud checkout (used for fixtures)")
    parser.add_argument("--alot", help="tam-alot checkout (default: sibling ../tam-alot)")
    parser.add_argument("--minor", action="store_true",
                        help="take the minor bump instead of the patch bump")
    parser.add_argument("--summary", help="one-line change summary (default: derived)")
    parser.add_argument("--prefix", default="~/.local", help="install prefix")
    parser.add_argument("--no-push", action="store_true", help="commit and install but do not push dev")
    parser.add_argument("--dry-run", action="store_true",
                        help="preview collected changes and proposed versions; change nothing")
    return parser.parse_args(argv)


def preflight_repo(root, label):
    branch_res = dev.run_git(root, "symbolic-ref", "--quiet", "--short", "HEAD", check=False)
    branch = branch_res.stdout.strip() if branch_res.returncode == 0 else ""
    if branch != "dev":
        raise dev.DevError(f"{label}: must be on branch 'dev' (current: {branch or 'detached HEAD'}).")
    git_dir_res = dev.run_git(root, "rev-parse", "--git-dir")
    git_dir = Path(git_dir_res.stdout.strip())
    if not git_dir.is_absolute():
        git_dir = (root / git_dir).resolve()
    for op_name, marker in (("merge", git_dir / "MERGE_HEAD"),
                            ("rebase", git_dir / "rebase-merge"),
                            ("rebase", git_dir / "rebase-apply"),
                            ("cherry-pick", git_dir / "CHERRY_PICK_HEAD")):
        if marker.exists():
            raise dev.DevError(f"{label}: {op_name} in progress ({marker.name} exists).")


def scope_covers(repo, repo_scope, rel_path):
    """True if rel_path is at or under repo_scope for the named repo."""
    prefix = f"{repo}/"
    if repo_scope == repo or not repo_scope:
        return True
    rel_scope = repo_scope[len(prefix):] if repo_scope.startswith(prefix) else repo_scope
    if not rel_scope:
        return True
    path_obj = PurePosixPath(rel_path)
    scope_obj = PurePosixPath(rel_scope)
    return path_obj == scope_obj or scope_obj in path_obj.parents


def scan_repo(root, repo, owner, session):
    """Parse git status and active tam-work claims; group knowledge/command/other."""
    claims_res = subprocess.run(
        ["tam-work", "status", "--json", "--repo", repo],
        cwd=str(root),
        capture_output=True,
        text=True,
        check=False,
    )
    if claims_res.returncode != 0:
        detail = (claims_res.stderr or claims_res.stdout).strip()
        raise dev.DevError(f"tam-work status failed for {repo}: {detail}")
    try:
        all_claims = json.loads(claims_res.stdout or "[]")
    except json.JSONDecodeError as exc:
        raise dev.DevError(f"invalid JSON from tam-work status: {exc}") from exc
    other_claims = [row for row in all_claims
                    if row.get("status") != "released"
                    and not (row.get("owner") == owner and row.get("session") == session)]
    status_res = dev.run_git(root, "status", "--porcelain=v1", "-z", "--untracked-files=all")
    tokens = status_res.stdout.split("\0")
    paths, untracked, excluded, seen = [], set(), [], set()
    idx = 0
    while idx < len(tokens):
        entry = tokens[idx]
        idx += 1
        if len(entry) < 4:
            continue
        xy, path = entry[:2], entry[3:].rstrip("/")
        if dev.is_generated_path(path):
            continue
        match = next((row for row in other_claims
                      if any(scope_covers(repo, s, path) for s in row.get("scopes", []))), None)
        if match is not None:
            excluded.append((path, match))
            continue
        if path not in seen:
            seen.add(path)
            paths.append(path)
        if xy == "??":
            untracked.add(path)
    return {
        "paths": paths,
        "untracked": untracked,
        "corpus": [p for p in paths if p.startswith("knowledge/")],
        "command": [p for p in paths if p.startswith("src/")],
        "other": [p for p in paths if not p.startswith("knowledge/") and not p.startswith("src/")],
        "excluded": excluded,
    }


def print_changes(label, changes):
    print(f"-- {label} --")
    for key, title in (("corpus", "Corpus (knowledge/)"), ("command", "Command (src/)"),
                       ("other", "Other")):
        if changes[key]:
            print(f"{title}:")
            for p in changes[key]:
                tag = " (untracked)" if p in changes["untracked"] else ""
                print(f"  {p}{tag}")
    for path, row in changes["excluded"]:
        print(f"  {path} (excluded: claimed by {row.get('owner')}, {row.get('id')})")
    if not changes["paths"]:
        print("  (clean)")


def read_alot_version(alot_root, from_head=False):
    if from_head:
        res = dev.run_git(alot_root, "show", "HEAD:VERSION")
        return res.stdout.strip()
    path = alot_root / "VERSION"
    if not path.is_file():
        raise dev.DevError("tam-alot VERSION not found")
    return path.read_text(encoding="utf-8").strip()


def bump_alot_version(alot_root, old_ver, new_ver):
    """Bump tam-alot VERSION and every roadmap place that names the version."""
    version_file = alot_root / "VERSION"
    if version_file.read_text(encoding="utf-8").strip() != old_ver:
        raise dev.DevError(f"tam-alot VERSION no longer reads {old_ver!r}")
    texts = {}
    dev.replace_once(texts, version_file, old_ver, new_ver)
    roadmap = alot_root / "ROADMAP.md"
    alot_patterns = [
        (r"^(- \*\*Current version:\*\* `)\d+\.\d+\.\d+(`.*)$", r"\g<1>" + new_ver + r"\g<2>"),
        (r"(^\| PH01 \| )\d+\.\d+\.\d+( \|)", r"\g<1>" + new_ver + r"\g<2>"),
        (r"(^### Phase PH01: Establish Volume 1 \()\d+\.\d+\.\d+(\))", r"\g<1>" + new_ver + r"\g<2>"),
        (r"(^\| )\d+\.\d+\.\d+( \| Move extended Guide)", r"\g<1>" + new_ver + r"\g<2>"),
    ]
    for pattern, replacement in alot_patterns:
        dev.replace_once(texts, roadmap, pattern, replacement, regex=True)
    dev.write_staged(texts)
    return ["VERSION", "ROADMAP.md"]


def default_summary(bud_changes, alot_changes, forced=None):
    if forced:
        return forced
    pages = bud_changes["corpus"] + [f"tam-alot/{p}" for p in alot_changes["corpus"]]
    rest = bud_changes["command"] + bud_changes["other"] + alot_changes["other"]
    if pages and not rest:
        if len(pages) == 1:
            return f"Update {pages[0]}"
        return f"Update {len(pages)} Guide pages"
    if len(bud_changes["paths"]) + len(alot_changes["paths"]) == 1:
        only = (bud_changes["paths"] or [f"tam-alot/{p}" for p in alot_changes["paths"]])[0]
        return f"Update {only}"
    return "Update Guide and tooling"


def step_build_and_test(bud_root, alot_root, has_command, bud_changes):
    print("== 4. Build and test ==")
    extra = ["SKIP_COVERAGE_CHECK=1"]
    if alot_root is not None:
        extra.append(f"TAM_ALOT_SRC={alot_root}")
    if not has_command:
        extra.append("SKIP_UNIT_TESTS=1")
    target = "test" if has_command else "corpus-check"
    res = dev.run_make(bud_root, target, *extra, stream=True)
    if res.returncode != 0:
        print()
        print("\n".join(dev.explain_test_failure(res.stdout, bud_changes)))
        raise dev.DevError(f"make {target} failed; nothing was committed.")
    if not has_command:
        repo_res = dev.run_make(bud_root, "check-repo", stream=True)
        if repo_res.returncode:
            raise dev.DevError("repository consistency check failed; nothing was committed.")
    print(f"make {target} passed.")


def commit_repo(root, rel_paths, untracked, subject):
    if not rel_paths:
        raise dev.DevError("nothing to commit: no paths supplied; "
                           "caller must skip repos without changes.")
    to_add = [p for p in rel_paths if p in untracked]
    if to_add:
        dev.run_git(root, "add", "--", *to_add)
    dev.run_git(root, "commit", "-m", subject, "--", *rel_paths)
    sha = dev.run_git(root, "rev-parse", "--short", "HEAD").stdout.strip()
    print(f"Committed {sha}: {subject}")
    return sha


def push_repo(root, label):
    up_res = dev.run_git(root, "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}",
                         check=False)
    if up_res.returncode != 0:
        return f"{label}: not pushed (no upstream)"
    dev.run_git(root, "fetch")
    ahead = dev.run_git(root, "log", "--oneline", "HEAD..@{u}").stdout.strip()
    if ahead:
        print(f"{label}: upstream has new commits; not pushing.")
        return f"{label}: not pushed (upstream has new commits)"
    dev.run_git(root, "push", "origin", "dev")
    print(f"{label}: pushed dev to origin.")
    return f"{label}: pushed origin/dev"


def step_install(bud_root, alot_root, raw_prefix, has_command, corpus_only):
    print("== 6. Install ==")
    expanded = os.path.expanduser(raw_prefix)
    if Path(expanded).resolve() == Path("/usr/local").resolve():
        raise dev.DevError("refusing to install to /usr/local.")
    if has_command:
        cmd_res = dev.run_make(bud_root, "command", stream=True)
        if cmd_res.returncode != 0:
            raise dev.DevError(f"make command failed:\n{cmd_res.stdout.strip()}")
    alot_arg = [f"TAM_ALOT_SRC={alot_root}"] if alot_root is not None else []
    if alot_root is not None:
        target = "install-full"
    elif corpus_only:
        target = "install-corpus"
    else:
        target = "install"
    inst_res = dev.run_make(bud_root, target, f"PREFIX={expanded}", *alot_arg)
    if inst_res.returncode != 0:
        raise dev.DevError(f"make {target} PREFIX={expanded} failed:\n{inst_res.stdout.strip()}")
    type_res = subprocess.run(["bash", "-c", "type -a tam"], capture_output=True,
                              text=True, check=False)
    if type_res.stdout.strip():
        print(type_res.stdout.strip())
    expected_bin = str(Path(expanded) / "bin" / "tam")
    first_line = type_res.stdout.splitlines()[0] if type_res.stdout else ""
    first_path = first_line.split(" is ", 1)[1].strip() if " is " in first_line else ""
    if not first_path or Path(first_path).resolve() != Path(expected_bin).resolve():
        raise dev.DevError(f"expected first 'type -a tam' entry to be {expected_bin}, "
                           f"got {first_line or '(none)'}")
    ver_res = subprocess.run([expected_bin, "--version"], capture_output=True,
                             text=True, check=False)
    if ver_res.returncode != 0:
        raise dev.DevError(f"{expected_bin} --version failed:\n{ver_res.stderr.strip()}")
    print(ver_res.stdout.rstrip())
    print("Reminder: run 'hash -r' in your interactive shell to refresh command lookup.")
    return expanded


def main(argv=None, root=None, alot=None):
    parsed = parse_args(argv)
    bud_root = Path(root).resolve() if root else Path(__file__).resolve().parent.parent
    alot_root = Path(alot or parsed.alot).resolve() if (alot or parsed.alot) else alot_default(bud_root)
    if alot_root is not None and not alot_root.is_dir():
        raise dev.DevError(f"tam-alot checkout not found: {alot_root}")
    ts = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    claim_state = {"owner": "fred", "session": f"make-update-{ts}", "active": False}
    committed = []

    def release_all(note):
        # tam-work finish is checkout-scoped and update.py claims in both
        # checkouts; releasing only bud_root leaks the alot claim, which then
        # blocks the retry by excluding VERSION/ROADMAP.md as foreign-claimed.
        dev.release_claim(bud_root, claim_state, note=note)
        if alot_root is not None:
            claim_state["active"] = True
            dev.release_claim(alot_root, claim_state, note=note)

    def handle_signal(signum, _frame):
        release_all(f"make update interrupted (signal {signum})")
        print(f"\nInterrupted by signal {signum}.", file=sys.stderr)
        sys.exit(128 + signum)

    old_sigint = signal.signal(signal.SIGINT, handle_signal)
    old_sigterm = signal.signal(signal.SIGTERM, handle_signal)
    try:
        print("== 1. Preflight ==")
        if shutil.which("tam-work") is None:
            raise dev.DevError("tam-work not found on PATH.")
        preflight_repo(bud_root, BUD_REPO)
        if alot_root is not None:
            preflight_repo(alot_root, ALOT_REPO)
        print("Preflight ok: on dev, tam-work ready.")

        print("== 2. Collect changes ==")
        bud = scan_repo(bud_root, BUD_REPO, claim_state["owner"], claim_state["session"])
        alot_changes = (scan_repo(alot_root, ALOT_REPO, claim_state["owner"], claim_state["session"])
                        if alot_root is not None else
                        {"paths": [], "untracked": set(), "corpus": [], "command": [],
                         "other": [], "excluded": []})
        print_changes(BUD_REPO, bud)
        if alot_root is not None:
            print_changes(ALOT_REPO, alot_changes)
        if not bud["paths"] and not alot_changes["paths"]:
            print("Nothing to update.")
            return 0
        if parsed.dry_run:
            for label, old, kind in _proposed_bumps(bud_root, alot_root, bud, alot_changes,
                                                   parsed.minor):
                print(f"{label}: {old} -> {kind}")
            print("Dry run: nothing was written, built or committed.")
            return 0

        print("== 3. Versions ==")
        today = datetime.now().strftime("%Y-%m-%d")
        bump_kind = "minor" if parsed.minor else "patch"
        summary = default_summary(bud, alot_changes, parsed.summary)
        bud_corpus_ver = bud_cmd_ver = alot_ver = None
        alot_bumped = []
        if bud["corpus"]:
            wt = dev.read_corpus_version(bud_root)
            head = dev.read_corpus_version(bud_root, from_head=True)
            if wt != head:
                bud_corpus_ver = wt
                print(f"Corpus: already bumped to {wt}")
            else:
                patch, minor = dev.next_versions(head, "corpus")
                bud_corpus_ver = minor if parsed.minor else patch
                dev.step_claim(bud_root, ["knowledge/version", "ROADMAP.md"], claim_state,
                               print_heading=False)
                dev.apply_corpus_version_edits(bud_root, head, bud_corpus_ver, summary, today)
                for rel in ("knowledge/version", "ROADMAP.md"):
                    if rel not in bud["paths"]:
                        bud["paths"].append(rel)
                bud["corpus"].append("knowledge/version")
                print(f"Corpus: {head} -> {bud_corpus_ver} ({bump_kind})")
        if bud["command"]:
            wt = dev.read_command_version(bud_root)
            head = dev.read_command_version(bud_root, from_head=True)
            if wt != head:
                bud_cmd_ver = wt
                print(f"Command: already bumped to {wt}")
            else:
                patch, minor = dev.next_versions(head, "command")
                bud_cmd_ver = minor if parsed.minor else patch
                dev.step_claim(bud_root, ["src/version.h", "tests/run.sh", "ROADMAP.md",
                                          "docs/plans/development.md"], claim_state,
                               print_heading=False)
                dev.apply_command_version_edits(bud_root, head, bud_cmd_ver, bump_kind,
                                                summary, today)
                for rel in ("src/version.h", "tests/run.sh", "ROADMAP.md",
                            "docs/plans/development.md"):
                    if rel not in bud["paths"]:
                        bud["paths"].append(rel)
                print(f"Command: {head} -> {bud_cmd_ver} ({bump_kind})")
        if alot_root is not None and alot_changes["corpus"]:
            wt = read_alot_version(alot_root)
            head = read_alot_version(alot_root, from_head=True)
            if wt != head:
                alot_ver = wt
                print(f"Volume 1: already bumped to {wt}")
            else:
                patch, minor = dev.next_versions(head, "tam-alot corpus")
                alot_ver = minor if parsed.minor else patch
                dev.step_claim(alot_root, ["VERSION", "ROADMAP.md"], claim_state,
                               print_heading=False)
                alot_bumped = bump_alot_version(alot_root, head, alot_ver)
                for rel in alot_bumped:
                    if rel not in alot_changes["paths"]:
                        alot_changes["paths"].append(rel)
                print(f"Volume 1: {head} -> {alot_ver} ({bump_kind})")

        has_command = bool(bud["command"])
        step_build_and_test(bud_root, alot_root, has_command, bud)

        print("== 5. Commit ==")
        bud_sha = None
        alot_sha = None
        if bud["paths"]:
            dev.step_claim(bud_root, bud["paths"], claim_state, print_heading=False)
            bud_subject = dev.build_default_subject(summary, bud_corpus_ver, bud_cmd_ver)
            bud_sha = commit_repo(bud_root, bud["paths"], bud["untracked"], bud_subject)
            committed.append((f"{BUD_REPO}@{bud_sha}", bud_subject))
        if alot_root is not None and alot_changes["paths"]:
            dev.step_claim(alot_root, alot_changes["paths"], claim_state, print_heading=False)
            alot_subject = f"{summary}; corpus {alot_ver}" if alot_ver else summary
            alot_sha = commit_repo(alot_root, alot_changes["paths"],
                                   alot_changes["untracked"], alot_subject)
            committed.append((f"{ALOT_REPO}@{alot_sha}", alot_subject))

        dev.step_index_followup(bud_root, bud_sha or alot_sha, claim_state, committed)

        prefix = step_install(bud_root, alot_root, parsed.prefix, has_command,
                              corpus_only=not has_command)

        print("== 7. Push ==")
        push_states = []
        if parsed.no_push:
            push_states.append("not pushed (--no-push)")
        else:
            push_states.append(push_repo(bud_root, BUD_REPO))
            if alot_root is not None and any(s.startswith(f"{ALOT_REPO}@") for s, _ in committed):
                push_states.append(push_repo(alot_root, ALOT_REPO))

        print("== 8. Done ==")
        print("Commits: " + ", ".join(f"{sha} ({subj})" for sha, subj in committed))
        versions = []
        if bud_corpus_ver:
            versions.append(f"corpus {bud_corpus_ver}")
        if bud_cmd_ver:
            versions.append(f"command {bud_cmd_ver}")
        if alot_ver:
            versions.append(f"volume 1 {alot_ver}")
        print("Versions: " + (", ".join(versions) if versions else "unchanged"))
        print(f"Install prefix: {prefix}")
        print("Push state: " + "; ".join(push_states))
        return 0
    except dev.DevError as err:
        print(f"Error: {err}", file=sys.stderr)
        return 1
    finally:
        release_all("make update cleanup")
        signal.signal(signal.SIGINT, old_sigint)
        signal.signal(signal.SIGTERM, old_sigterm)


def _proposed_bumps(bud_root, alot_root, bud, alot_changes, minor):
    """Version transitions a dry run would apply."""
    out = []
    kind = "minor" if minor else "patch"
    if bud["corpus"]:
        head = dev.read_corpus_version(bud_root, from_head=True)
        patch, minor_v = dev.next_versions(head, "corpus")
        out.append(("Corpus", head, minor_v if minor else patch))
    if bud["command"]:
        head = dev.read_command_version(bud_root, from_head=True)
        patch, minor_v = dev.next_versions(head, "command")
        out.append(("Command", head, minor_v if minor else patch))
    if alot_root is not None and alot_changes["corpus"]:
        head = read_alot_version(alot_root, from_head=True)
        patch, minor_v = dev.next_versions(head, "tam-alot corpus")
        out.append(("Volume 1", head, minor_v if minor else patch))
    return [(label, old, f"{new} ({kind})") for label, old, new in out]


if __name__ == "__main__":
    sys.exit(main())

