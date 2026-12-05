#!/usr/bin/python3 -I
"""Verify an installed Tamlinux source workstation as the regular user."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from preflight import runtime_problems
from transaction import CULTIVAR_LINKS, Installation, PAYLOAD_CURRENT, clipboard_problems, read_json


def cursor_problems(root):
    icons = root / "usr/share/icons"
    themes = []
    index = icons / "default/index.theme"
    if index.is_file() and os.access(index, os.R_OK):
        for line in index.read_text().splitlines():
            if line.strip().startswith("Inherits="):
                themes.extend(item.strip() for item in line.split("=", 1)[1].split(",") if item.strip())
    if not themes:
        themes = ["Adwaita"]
    for theme in themes:
        candidate = icons / theme / "cursors/left_ptr"
        if candidate.is_file() and os.access(candidate, os.R_OK):
            return []
    return [f"default cursor theme chain ({', '.join(themes)}) has no readable cursors/left_ptr"]


def notes_problems(root):
    runtime = root / PAYLOAD_CURRENT
    version_file = runtime / "VERSION"
    bundle_file = runtime / "BUNDLE"
    notes_file = runtime / "share/tamlinux/version-notes.txt"
    version = None
    if version_file.is_file() and os.access(version_file, os.R_OK):
        version = version_file.read_text().strip() or None
    elif bundle_file.is_file() and os.access(bundle_file, os.R_OK):
        for line in bundle_file.read_text().splitlines():
            if line.startswith("version "):
                version = line.split(" ", 1)[1].strip()
                break
    else:
        return [f"missing or unreadable runtime identity: {version_file}"]
    if not version:
        return [f"missing version in {version_file if version_file.exists() else bundle_file}"]
    if not notes_file.is_file() or not os.access(notes_file, os.R_OK):
        return [f"missing or unreadable version notes: {notes_file}"]
    lines = notes_file.read_text().splitlines()
    expected_header = f"Tamlinux {version} version notes"
    if not lines or lines[0].strip() != expected_header:
        actual = lines[0] if lines else "<empty>"
        return [f"version notes header is {actual!r}, expected {expected_header!r}"]
    body = "\n".join(lines[1:]).strip()
    if not body:
        return [f"version notes body is empty in {notes_file}"]
    return []


def terminal_problems(root):
    problems = []
    for name in ("tam-last", "tam-launch-terminal"):
        path = root / PAYLOAD_CURRENT / "bin" / name
        if not (path.is_file() and os.access(path, os.X_OK)):
            problems.append(f"terminal command not executable: /{path.relative_to(root)}")
    return problems


def browser_problems(root):
    path = root / "usr/bin/chromium"
    if not (path.is_file() and os.access(path, os.X_OK)):
        return [f"default browser command not executable: /{path.relative_to(root)}"]
    return []


def man_problems(root):
    profile = root / "etc/profile.d/tamlinux.sh"
    if profile.is_file() and os.access(profile, os.R_OK):
        text = profile.read_text()
        if "/usr/lib/tamlinux/current/bin" not in text:
            return [f"profile drop-in does not expose cultivar bin for man-db discovery: {profile}"]
    staged_man = root / PAYLOAD_CURRENT / "share/man"
    if staged_man.is_dir():
        for page in sorted(staged_man.rglob("*")):
            if page.is_file():
                rel = page.relative_to(staged_man)
                if not (page.is_file() and os.access(page, os.R_OK)):
                    return [f"cultivar manual page is unreadable: {page}"]
    return []


def permission_problems(system):
    problems = []
    if system.pending.exists():
        return [f"unfinished source transaction present: {system.pending}"]
    active = system.current()
    digest = active.get("current")
    if not digest:
        return [f"no active source installation recorded in {system.active}"]
    manifest_path = system.manifest_path(digest)
    if not manifest_path.is_file() or not os.access(manifest_path, os.R_OK):
        return [f"active manifest is unreadable by current user: {manifest_path}"]
    receipt = read_json(manifest_path)
    runtime = system.root / PAYLOAD_CURRENT
    if not runtime.is_dir() or not os.access(runtime, os.R_OK | os.X_OK):
        problems.append(f"active runtime is not readable/traversable: {runtime}")
    for rel, expected_target in CULTIVAR_LINKS:
        link = system.root / rel
        if not link.is_symlink() or link.readlink().as_posix() != expected_target:
            problems.append(f"cultivar symlink missing or unexpected: {link}")
    for relative, (mode, _) in sorted(receipt.get("files", {}).items()):
        target = system.root / relative
        needed = os.R_OK | (os.X_OK if mode & 0o111 else 0)
        if not target.is_file() or not os.access(target, needed):
            problems.append(f"installed path unreadable or not executable: {target}")
            if len(problems) >= 20:
                problems.append("... (more permission errors omitted)")
                break
    return problems


def session_problems(system):
    runtime_pane = system.root / PAYLOAD_CURRENT / "bin/tam-pane"
    runtime_keys = system.root / PAYLOAD_CURRENT / "bin/tam-keys"
    runtime_dock = system.root / PAYLOAD_CURRENT / "bin/tam-dock"
    problems = []
    if runtime_pane.exists() and not (runtime_pane.is_file() and os.access(runtime_pane, os.X_OK)):
        problems.append(f"packaged tam-pane binary is not executable: {runtime_pane}")
    if runtime_keys.exists() and not (runtime_keys.is_file() and os.access(runtime_keys, os.X_OK)):
        problems.append(f"packaged tam-keys binary is not executable: {runtime_keys}")
    if runtime_dock.exists() and not (runtime_dock.is_file() and os.access(runtime_dock, os.X_OK)):
        problems.append(f"packaged tam-dock binary is not executable: {runtime_dock}")
    native_session = (system.root / "usr/lib/systemd/user/tam-pane-session.target").is_file()
    if native_session:
        for name in ("tam-app", "xdg-desktop-portal-tamlinux", "tam-capture-portal-picker"):
            path = runtime_pane.parent / name
            if not path.is_file() or not os.access(path, os.X_OK):
                problems.append(f"missing native session executable: {path}")
        for name in ("portals/tamlinux.portal", "tam-pane-portals.conf"):
            path = system.root / "usr/share/xdg-desktop-portal" / name
            if not path.is_file():
                problems.append(f"missing native portal registration: {path}")
    if system.root != Path("/"):
        return problems
    config = Path(os.environ.get("XDG_CONFIG_HOME") or Path(os.environ["HOME"]) / ".config")
    required_settings = ["tamlinux/session/tam-pane.lua"]
    if not native_session:
        required_settings.append("uwsm/env.d/10-tamlinux.sh")
    for rel in required_settings:
        target = config / rel
        if not target.is_file() or not os.access(target, os.R_OK):
            continue
        text = target.read_text()
        if "/nix/store/" in text:
            problems.append(f"session setting still references retired runtime: {target}")
    return problems


UNIT_EXEC_KEYS = ("ExecStart", "ExecStartPre", "ExecStartPost", "ExecReload", "ExecStop", "ExecStopPost")


def unit_problems(root, receipt, check_foreign=True):
    """Check the user units this cultivar staged can be found and started.

    A unit left under the cultivar prefix is invisible to systemd. A unit's
    program must exist: always inside /usr/lib/tamlinux, and elsewhere
    (rootstock programs) when check_foreign is set, as on a live system.
    A missing rootstock program guarded by ConditionPathExists= is skipped
    because systemd skips the unit cleanly when that optional path is absent.
    """
    problems = []
    stranded = f"{PAYLOAD_CURRENT}/share/systemd/"
    for name in sorted(receipt.get("files", {})):
        if name.startswith(stranded):
            problems.append(f"systemd unit staged outside systemd's search path: /{name}")
            continue
        if not name.startswith("usr/lib/systemd/user/") or "/" in name[len("usr/lib/systemd/user/"):]:
            continue
        unit = root / name
        if not name.endswith(".service") or not unit.is_file():
            continue
        lines = unit.read_text().splitlines()
        guarded = set()
        for raw in lines:
            key, sep, value = raw.strip().partition("=")
            if sep and key.strip() == "ConditionPathExists":
                cond = value.strip()
                if cond.startswith("/"):
                    guarded.add(cond)
        for raw in lines:
            key, sep, value = raw.strip().partition("=")
            if not sep or key.strip() not in UNIT_EXEC_KEYS:
                continue
            words = value.strip().lstrip("-@:+!|").split()
            if not words or not words[0].startswith("/"):
                continue
            program = words[0]
            cultivar_program = program.startswith("/usr/lib/tamlinux/")
            if not cultivar_program and not check_foreign:
                continue
            path = root / program.lstrip("/")
            if not cultivar_program and program in guarded and not path.exists():
                continue
            if not path.is_file() or not os.access(path, os.X_OK):
                problems.append(f"user unit {Path(name).name} runs a missing program: {program}")
    return problems


def verify_root(root, check_runtime=True):
    system = Installation(root)
    problems = []
    problems.extend(permission_problems(system))
    problems.extend(cursor_problems(root))
    problems.extend(notes_problems(root))
    problems.extend(terminal_problems(root))
    problems.extend(browser_problems(root))
    problems.extend(man_problems(root))
    active = system.current().get("current")
    receipt = (read_json(system.manifest_path(active)) or {}) if active else {}
    problems.extend(clipboard_problems(receipt))
    problems.extend(unit_problems(root, receipt, check_foreign=check_runtime))
    if check_runtime:
        problems.extend(runtime_problems(root, twig="tam-twig" in receipt.get("components", {})))
    problems.extend(session_problems(system))
    return problems


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path("/"))
    parser.add_argument("--skip-runtime", action="store_true")
    args = parser.parse_args(argv)
    root = args.root.resolve(strict=True)
    if root == Path("/") and os.geteuid() == 0:
        raise ValueError("run make verify as your regular user, not root")
    problems = verify_root(root, check_runtime=not args.skip_runtime)
    if problems:
        raise ValueError("post-install verification failed:\n  " + "\n  ".join(problems))
    print("Tamlinux source verification passed (permissions, cursor, version notes, terminal, browser, user units, prerequisites).")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as exc:
        raise SystemExit(f"Tamlinux source verify: {exc}")
