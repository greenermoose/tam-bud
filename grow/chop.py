"""Plan and execute a Tamlinux stump cut back to a bare Arch rootstock."""
from datetime import datetime
import json
import os
from pathlib import Path
import pwd
import re
import shutil
import subprocess

from transaction import Installation, read_json

ARCH_ROOTSTOCK = Path(__file__).resolve().with_name("arch-rootstock")

# Installed packages that `tam chop` must never propose removing.
# Kernels are checked as a group: at least one installed kernel must survive
# if any kernel package is currently installed.
PROTECTED_CORE = frozenset({
    "base",
    "bash",
    "coreutils",
    "filesystem",
    "glibc",
    "openssh",
    "pacman",
    "systemd",
})
KERNEL_PACKAGES = frozenset({"linux", "linux-lts", "linux-zen", "linux-hardened"})

USER_ARCHIVE_RELPATHS = (
    ".config/tamlinux",
    ".config/uwsm",
    ".config/xdg-terminals.list",
    ".config/chromium-flags.conf",
    ".config/autostart",
    ".config/bash/tamlinux",
    ".local/state/tamlinux",
)

_DEP_STRIP_RE = re.compile(r"[:<>=].*$")


def _strip_dep_name(spec):
    return _DEP_STRIP_RE.sub("", spec.strip()).strip()


def read_package_list(path):
    """Read newline-separated package names, ignoring comments and blanks."""
    names = []
    for raw in Path(path).read_text().splitlines():
        line = raw.split("#", 1)[0].strip()
        if line:
            names.append(line)
    return names


def parse_pacman_desc(text):
    """Parse a Pacman local DB `desc` file into {name, depends, provides}."""
    section = None
    name = None
    depends = []
    provides = []
    for raw in text.splitlines():
        line = raw.strip()
        if not line:
            section = None
            continue
        if line.startswith("%") and line.endswith("%"):
            section = line
            continue
        if section == "%NAME%":
            name = line
        elif section == "%DEPENDS%":
            dep = _strip_dep_name(line)
            if dep:
                depends.append(dep)
        elif section == "%PROVIDES%":
            prov = _strip_dep_name(line)
            if prov:
                provides.append(prov)
    if not name:
        return None
    return {"name": name, "depends": depends, "provides": provides}


def read_local_pacman_db(dbpath):
    """Return {pkg_name: {name, depends, provides, dir}} from a Pacman DB."""
    local_dir = Path(dbpath) / "local"
    if not local_dir.is_dir():
        raise ValueError(f"Pacman local database not found at {local_dir}")
    packages = {}
    for entry in sorted(local_dir.iterdir()):
        if not entry.is_dir():
            continue
        desc = entry / "desc"
        if not desc.is_file():
            continue
        info = parse_pacman_desc(desc.read_text(errors="replace"))
        if info:
            info["dir"] = entry
            packages[info["name"]] = info
    if not packages:
        raise ValueError(f"Pacman local database at {local_dir} has no packages")
    return packages


def transitive_keep_set(installed, seeds):
    """Expand installed seed packages to their full transitive dependency closure."""
    providers = {}
    for pkg, info in installed.items():
        providers.setdefault(pkg, []).append(pkg)
        for prov in info["provides"]:
            providers.setdefault(prov, []).append(pkg)

    keep = set()
    queue = [s for s in seeds if s in installed]
    while queue:
        current = queue.pop()
        if current in keep:
            continue
        keep.add(current)
        for dep in installed[current]["depends"]:
            if dep in installed:
                if dep not in keep:
                    queue.append(dep)
            else:
                for provider in providers.get(dep, ()):
                    if provider not in keep:
                        queue.append(provider)
    return keep


def check_safety_floor(installed, keep):
    """Refuse plans that would remove critical boot, login, or SSH packages."""
    installed_names = set(installed)
    removed = installed_names - keep
    blocked = sorted(pkg for pkg in PROTECTED_CORE if pkg in removed)
    installed_kernels = sorted(KERNEL_PACKAGES & installed_names)
    if installed_kernels and not (set(installed_kernels) & keep):
        blocked.extend(installed_kernels)
    if blocked:
        raise ValueError(
            "refusing to remove protected rootstock packages: " + ", ".join(blocked)
        )


def active_graphical_sessions():
    """Return list of (session_id, session_type) for active Wayland/X11 sessions."""
    if not shutil.which("loginctl"):
        return []
    result = subprocess.run(
        ["/usr/bin/loginctl", "--no-pager", "list-sessions", "--no-legend"],
        capture_output=True, text=True, check=False,
    )
    if result.returncode != 0:
        return []
    graphical = []
    for line in result.stdout.splitlines():
        parts = line.split()
        if not parts:
            continue
        sid = parts[0]
        kind = subprocess.run(
            ["/usr/bin/loginctl", "--no-pager", "show-session", "-p", "Type", "--value", "--", sid],
            capture_output=True, text=True, check=False,
        ).stdout.strip()
        if kind not in ("", "tty", "unspecified"):
            graphical.append((sid, kind))
    return graphical


def resolve_user_home(user_home=None):
    """Resolve the target user's home directory and (uid, gid) for config archiving."""
    if user_home is not None:
        path = Path(user_home).resolve()
        return path, None
    for env_key in ("PKEXEC_UID", "SUDO_UID"):
        raw = os.environ.get(env_key)
        if raw and raw.isdigit() and int(raw) != 0:
            pw = pwd.getpwuid(int(raw))
            return Path(pw.pw_dir), (pw.pw_uid, pw.pw_gid)
    sudo_user = os.environ.get("SUDO_USER")
    if sudo_user and sudo_user != "root":
        pw = pwd.getpwnam(sudo_user)
        return Path(pw.pw_dir), (pw.pw_uid, pw.pw_gid)
    return Path.home(), None


def discover_user_config_targets(home):
    """Return relative paths under `home` that exist and would be archived."""
    home = Path(home)
    return [rel for rel in USER_ARCHIVE_RELPATHS if (home / rel).exists() or (home / rel).is_symlink()]


def cultivar_rootstock_seeds(cultivar_repo, ref="HEAD", rootstock="arch-systemd"):
    """Read rootstock core seeds from pinned tamlinux/rootstocks.json, or None to fall back."""
    if not cultivar_repo or not (Path(cultivar_repo) / ".git").exists():
        return None
    result = subprocess.run(
        ["/usr/bin/git", "-C", str(cultivar_repo), "show", f"{ref}:rootstocks.json"],
        env={"PATH": "/usr/bin:/bin", "LC_ALL": "C.UTF-8", "GIT_NO_LAZY_FETCH": "1"},
        capture_output=True, text=True, check=False,
    )
    if result.returncode != 0:
        return None
    data = json.loads(result.stdout)
    rs = data.get("rootstocks", {}).get(rootstock)
    if not rs or "core_seeds" not in rs:
        return None
    seeds = []
    for group in rs["core_seeds"].values():
        seeds.extend(group)
    return seeds


def plan_chop(
    root,
    *,
    baseline=None,
    snapshot_db=None,
    rootstock_file=ARCH_ROOTSTOCK,
    cultivar_repo=None,
    cultivar_ref="HEAD",
    rootstock="arch-systemd",
    extra_keep=(),
    remove_self=False,
    archive_user_config=False,
    user_home=None,
    no_snapshot=False,
):
    """Compute a dry-run stump-cut plan without modifying disk."""
    root = Path(root).resolve(strict=True)
    if baseline is not None and snapshot_db is not None:
        raise ValueError("pass at most one of --baseline or --snapshot-db")

    dbpath = root / "var/lib/pacman"
    installed = read_local_pacman_db(dbpath)
    extra = {pkg.strip() for pkg in extra_keep if pkg.strip()}

    if baseline is not None:
        baseline_path = Path(baseline).resolve(strict=True)
        requested = set(read_package_list(baseline_path)) | extra
        keep = {pkg for pkg in requested if pkg in installed}
        source = f"baseline:{baseline_path}"
    elif snapshot_db is not None:
        snap_path = Path(snapshot_db).resolve(strict=True)
        snap_pkgs = read_local_pacman_db(snap_path)
        requested = set(snap_pkgs) | extra
        keep = {pkg for pkg in requested if pkg in installed}
        source = f"snapshot-db:{snap_path}"
    else:
        json_seeds = cultivar_rootstock_seeds(cultivar_repo, cultivar_ref, rootstock)
        if json_seeds is not None:
            seeds = set(json_seeds) | extra
            source = f"rootstocks.json:{rootstock}"
        else:
            seeds = set(read_package_list(rootstock_file)) | extra
            source = f"arch-rootstock:{rootstock_file}"
        keep = transitive_keep_set(installed, seeds)

    check_safety_floor(installed, keep)
    remove = sorted(set(installed) - keep)

    system = Installation(root)
    active = system.current()
    current_digest = active.get("current")
    scion_version = None
    if current_digest:
        manifest = read_json(system.manifest_path(current_digest)) or {}
        scion_version = manifest.get("version", "unknown")

    self_targets = []
    if remove_self:
        for rel in ("usr/bin/tam", "usr/share/doc/tamlinux"):
            target = root / rel
            if target.exists() or target.is_symlink():
                self_targets.append(rel)

    archive_home = None
    archive_paths = []
    if archive_user_config:
        home_path, _ = resolve_user_home(user_home)
        archive_home = str(home_path)
        archive_paths = discover_user_config_targets(home_path)

    graphical = active_graphical_sessions() if root == Path("/") else []

    return {
        "root": str(root),
        "baseline_source": source,
        "installed_count": len(installed),
        "keep_count": len(keep),
        "remove_count": len(remove),
        "remove_packages": remove,
        "scion_digest": current_digest,
        "scion_version": scion_version,
        "remove_self": remove_self,
        "self_targets": self_targets,
        "archive_user_config": archive_user_config,
        "archive_home": archive_home,
        "archive_paths": archive_paths,
        "snapshot": (root == Path("/") and not no_snapshot),
        "graphical_sessions": [{"id": sid, "type": kind} for sid, kind in graphical],
    }


def format_plan(plan, *, applied=False, snapshot_id=None, archive_dir=None):
    lines = [
        f"Target root:      {plan['root']}",
        f"Baseline source:  {plan['baseline_source']}",
        f"Active scion:     "
        + (f"Tamlinux {plan['scion_version']} ({plan['scion_digest'][:12]})"
           if plan["scion_digest"] else "none"),
        f"Keep /usr/bin/tam: {'no (--self)' if plan['remove_self'] else 'yes'}",
        f"Packages:         {plan['installed_count']} installed, "
        f"{plan['keep_count']} keep, {plan['remove_count']} remove",
    ]
    if plan["remove_packages"]:
        lines.append("Packages to remove:")
        for pkg in plan["remove_packages"]:
            lines.append(f"  {pkg}")
    if plan["archive_user_config"]:
        if plan["archive_paths"]:
            lines.append(f"User config to archive from {plan['archive_home']}:")
            for rel in plan["archive_paths"]:
                lines.append(f"  {rel}")
        else:
            lines.append(f"User config to archive from {plan['archive_home']}: none found")
    if applied:
        if snapshot_id is not None:
            lines.append(f"Rollback point:   Snapper snapshot #{snapshot_id}")
        if archive_dir is not None:
            lines.append(f"Archived config:  {archive_dir}")
        lines.append("Stump cut complete.")
    else:
        if plan["graphical_sessions"]:
            active_desc = ", ".join(f"{s['id']} ({s['type']})" for s in plan["graphical_sessions"])
            lines.append(f"Warning: active graphical session detected: {active_desc}")
        lines.append("Dry run only. Re-run with --apply from a text console to execute this stump cut.")
    return "\n".join(lines)


def _archive_user_paths(home, relpaths, owner_ids=None):
    if not relpaths:
        return None
    home = Path(home)
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    dest = home / f"tam-old-{stamp}"
    suffix = 1
    while dest.exists():
        dest = home / f"tam-old-{stamp}-{suffix}"
        suffix += 1
    dest.mkdir(parents=True, exist_ok=False)
    for rel in relpaths:
        src = home / rel
        if not (src.exists() or src.is_symlink()):
            continue
        dst = dest / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.move(str(src), str(dst))
    if owner_ids is not None and os.geteuid() == 0:
        uid, gid = owner_ids
        for dirpath, dirnames, filenames in os.walk(dest):
            os.chown(dirpath, uid, gid)
            for name in dirnames:
                os.lchown(os.path.join(dirpath, name), uid, gid)
            for name in filenames:
                os.lchown(os.path.join(dirpath, name), uid, gid)
    return dest


def apply_chop(
    root,
    *,
    baseline=None,
    snapshot_db=None,
    rootstock_file=ARCH_ROOTSTOCK,
    cultivar_repo=None,
    cultivar_ref="HEAD",
    rootstock="arch-systemd",
    extra_keep=(),
    remove_self=False,
    archive_user_config=False,
    user_home=None,
    no_snapshot=False,
):
    """Execute a stump cut on `root` (live `/` or an isolated test root)."""
    root = Path(root).resolve(strict=True)
    plan = plan_chop(
        root,
        baseline=baseline,
        snapshot_db=snapshot_db,
        rootstock_file=rootstock_file,
        cultivar_repo=cultivar_repo,
        cultivar_ref=cultivar_ref,
        rootstock=rootstock,
        extra_keep=extra_keep,
        remove_self=remove_self,
        archive_user_config=archive_user_config,
        user_home=user_home,
        no_snapshot=no_snapshot,
    )

    is_live = root == Path("/")
    snapshot_id = None

    if is_live:
        if os.geteuid() != 0:
            raise ValueError("live `tam chop --apply` must run as root (via sudo or pkexec)")
        if plan["graphical_sessions"]:
            active_desc = ", ".join(f"{s['id']} ({s['type']})" for s in plan["graphical_sessions"])
            raise ValueError(
                f"exit the graphical desktop first (active session: {active_desc})"
            )
        if not no_snapshot:
            if not shutil.which("snapper"):
                raise ValueError("snapper is unavailable; pass --no-snapshot only on a non-Snapper rootstock")
            snap = subprocess.run(
                ["/usr/bin/snapper", "-c", "root", "create", "-p", "-d", "pre-tam-chop"],
                capture_output=True, text=True, check=True,
            ).stdout.strip()
            snapshot_id = snap
            Path("/var/lib/tamlinux-stump-snap").write_text(snap + "\n")

    # Preserve standalone /usr/bin/tam and /usr/lib/tamlinux/grow across scion
    # uninstall when --self is not requested, so `tam grow` stays ready on the stump.
    preserved_tam = None
    preserved_grow = None
    if not remove_self and plan["scion_digest"] is not None:
        scion_tam = root / "usr/lib/tamlinux/current/bin/tam"
        direct_tam = root / "usr/bin/tam"
        src_tam = scion_tam if scion_tam.is_file() else (direct_tam if direct_tam.is_file() else None)
        if src_tam is not None:
            preserved_tam = src_tam.read_bytes()
        scion_grow = root / "usr/lib/tamlinux/current/lib/tamlinux/grow"
        if scion_grow.is_dir():
            preserved_grow = {
                item.name: item.read_bytes()
                for item in sorted(scion_grow.iterdir())
                if item.is_file()
            }

    # 1. Remove active Tamlinux scion if present.
    if plan["scion_digest"] is not None:
        system = Installation(root)
        with system.locked():
            system.uninstall()
        for rel in ("usr/lib/tamlinux", "var/lib/tamlinux"):
            target = root / rel
            if target.is_dir():
                try:
                    target.rmdir()
                except OSError:
                    pass

    # Restore standalone tam-bud + grow engine when keeping /usr/bin/tam.
    if preserved_tam is not None:
        tam_bin = root / "usr/bin/tam"
        tam_bin.parent.mkdir(parents=True, exist_ok=True)
        if tam_bin.is_symlink():
            tam_bin.unlink()
        tam_bin.write_bytes(preserved_tam)
        tam_bin.chmod(0o755)
    if preserved_grow:
        grow_dir = root / "usr/lib/tamlinux/grow"
        grow_dir.mkdir(parents=True, exist_ok=True)
        for name, content in preserved_grow.items():
            dst = grow_dir / name
            dst.write_bytes(content)
            dst.chmod(0o644)

    # 2. Remove tam-bud itself only when --self is requested.
    if remove_self:
        tam_bin = root / "usr/bin/tam"
        if tam_bin.is_file() or tam_bin.is_symlink():
            tam_bin.unlink()
        tam_grow = root / "usr/lib/tamlinux/grow"
        if tam_grow.is_dir():
            shutil.rmtree(tam_grow)
        tam_doc = root / "usr/share/doc/tamlinux"
        if tam_doc.is_dir():
            shutil.rmtree(tam_doc)

    # 3. Remove packages above the rootstock baseline.
    if plan["remove_packages"]:
        if is_live:
            subprocess.run(
                ["/usr/bin/pacman", "-R", "--noconfirm", "--", *plan["remove_packages"]],
                check=True,
            )
        else:
            installed = read_local_pacman_db(root / "var/lib/pacman")
            for pkg in plan["remove_packages"]:
                entry = installed.get(pkg)
                if entry is not None:
                    shutil.rmtree(entry["dir"])

    # 4. Optionally archive Tamlinux user configuration (never delete).
    archive_dir = None
    if archive_user_config and plan["archive_paths"]:
        home_path, owner_ids = resolve_user_home(user_home)
        archive_dir = _archive_user_paths(home_path, plan["archive_paths"], owner_ids=owner_ids)

    return {
        **plan,
        "applied": True,
        "snapshot_id": snapshot_id,
        "archive_dir": str(archive_dir) if archive_dir else None,
    }
