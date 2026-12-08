"""Stage a workstation scion from committed, local Git objects pinned in tamlinux."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile
import textwrap

from layout import (adopt_component_units, finish_session_units, has_session,
                    install as arrange_layout, install_session, render_commands)
from preflight import build_problems
from source_snapshot import snapshot
from transaction import PAYLOAD_CURRENT, _clone_or_copy, inventory, write_json

COMPONENTS = (
    "libtam", "tam-bud", "tam-alot", "tam-stem",
    "tam-edit", "tam-grid", "tam-last", "tam-clam", "tam-pane",
    "tam-view", "tam-knox", "tam-hide", "tam-keys", "tam-atom",
    "tam-clif", "tam-twig", "tam-dump", "tam-file", "tam-ring", "tam-math",
)
CACHE_SCHEMA = "v3"
CACHE_KEEP = 2
BUILD_ENV = {
    "PATH": "/usr/bin:/bin",
    "LC_ALL": "C.UTF-8",
    "PKG_CONFIG_LIBDIR": "/usr/lib/pkgconfig:/usr/share/pkgconfig",
    "GIT_NO_LAZY_FETCH": "1",
}


def git(repo, *args):
    return subprocess.check_output(["/usr/bin/git", "-C", repo, *args], env=BUILD_ENV)


def cultivar_repo_path(repos, cultivar_repo=None):
    return Path(cultivar_repo).resolve() if cultivar_repo else (Path(repos).resolve() / "tamlinux")


def _git_show_text(repo, ref, relpath):
    try:
        return git(repo, "show", f"{ref}:{relpath}").decode().strip()
    except subprocess.CalledProcessError:
        return None


def resolve_cultivar_ref(c_repo, cultivar=None, cultivar_ref="HEAD"):
    """Resolve --cultivar <name|version> to a commit in the local tamlinux repo."""
    if not cultivar:
        return git(c_repo, "rev-parse", f"{cultivar_ref}^{{commit}}").decode().strip()

    wanted = cultivar.strip()
    if not wanted:
        raise ValueError("cultivar name or version must not be empty")

    # 1. Exact Git tag (or v-prefixed tag) or commit-ish.
    for candidate in (f"refs/tags/{wanted}", f"refs/tags/v{wanted}", wanted):
        try:
            return git(c_repo, "rev-parse", "--verify", "--quiet",
                       f"{candidate}^{{commit}}").decode().strip()
        except subprocess.CalledProcessError:
            pass

    wanted_lower = wanted.casefold()

    # 2. Current HEAD VERSION or CULTIVAR match.
    head_commit = git(c_repo, "rev-parse", f"{cultivar_ref}^{{commit}}").decode().strip()
    head_ver = _git_show_text(c_repo, head_commit, "VERSION")
    head_name = _git_show_text(c_repo, head_commit, "CULTIVAR")
    if head_ver and (head_ver == wanted or head_ver.startswith(wanted + ".")):
        return head_commit
    if head_name and head_name.casefold() == wanted_lower:
        return head_commit

    # 3. Scan tags newest-first for matching VERSION or CULTIVAR.
    tags = git(c_repo, "tag", "--sort=-v:refname").decode().splitlines()
    known = set()
    if head_name or head_ver:
        known.add(f"{head_name or ''} {head_ver or ''}".strip())
    for tag in tags:
        tag = tag.strip()
        if not tag or "/" in tag:
            continue
        ver = _git_show_text(c_repo, tag, "VERSION")
        name = _git_show_text(c_repo, tag, "CULTIVAR")
        if name or ver:
            known.add(f"{name or ''} {ver or ''}".strip())
        if ver and (ver == wanted or ver.startswith(wanted + ".")):
            return git(c_repo, "rev-parse", f"refs/tags/{tag}^{{commit}}").decode().strip()
        if name and name.casefold() == wanted_lower:
            return git(c_repo, "rev-parse", f"refs/tags/{tag}^{{commit}}").decode().strip()

    sample = ", ".join(sorted(known)[:8]) if known else "none"
    raise ValueError(f"unknown cultivar '{wanted}' in {c_repo} (available: {sample})")


def component_checkout(repos, name):
    return repos / ("tam-twig" if name == "tam-dock" else name)


def locked_components(c_repo, product):
    lock = git(c_repo, "show", f"{product}:components.lock").decode()
    pins = {}
    for line in lock.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        name, revision = line.split()
        if (name not in (*COMPONENTS, "tam-dock") or name in pins or
                not re.fullmatch("[a-f0-9]{40}", revision)):
            raise ValueError(f"invalid component pin: {line}")
        pins[name] = revision
    if "tam-twig" in pins and "tam-dock" in pins:
        raise ValueError("components.lock must pin exactly one of tam-twig and tam-dock")
    return pins


def revisions(repos, cultivar_repo=None, cultivar_ref="HEAD", cultivar=None):
    repos = Path(repos).resolve()
    c_repo = cultivar_repo_path(repos, cultivar_repo)
    if not (c_repo / ".git").exists():
        raise ValueError(f"tamlinux: local cultivar repository required in {c_repo}")
    product = resolve_cultivar_ref(c_repo, cultivar=cultivar, cultivar_ref=cultivar_ref)
    pins = locked_components(c_repo, product)
    for component in COMPONENTS:
        name = "tam-dock" if component == "tam-twig" and "tam-dock" in pins else component
        checkout = component_checkout(repos, name)
        if name not in pins or not (checkout / ".git").exists():
            raise ValueError(f"{name}: local clone and locked commit required in {repos}")
        try:
            git(checkout, "cat-file", "-e", f"{pins[name]}^{{commit}}")
        except subprocess.CalledProcessError as error:
            raise ValueError(f"{name}: fetch locked commit {pins[name]} into the local clone") from error
    bud_manifest = json.loads(git(repos / "tam-bud", "show",
                                  f"{pins['tam-bud']}:source-build.json"))
    if bud_manifest.get("tam_alot_revision") != pins["tam-alot"]:
        raise ValueError("tam-alot lock must match tam-bud/source-build.json")
    return {"tamlinux": product, **pins}


def wrap_version_notes(body, width=72):
    wrapped = []
    for raw_line in body.splitlines():
        line = raw_line.rstrip()
        if not line:
            wrapped.append("")
        elif line.startswith("- "):
            wrapped.append(textwrap.fill(line, width=width, subsequent_indent="  ",
                                         break_long_words=False, break_on_hyphens=False))
        else:
            wrapped.append(textwrap.fill(line, width=width,
                                         break_long_words=False, break_on_hyphens=False))
    return "\n".join(wrapped)


def render_version_notes(changelog, version):
    notes = changelog.split("\n## ")[1:]
    release = next((body for heading, _, body in (note.partition("\n") for note in notes)
                    if heading.split(" ", 1)[0].strip("[]") == version), None)
    if release is None:
        raise ValueError(f"CHANGELOG.md has no '## [{version}]' section")
    body = release.strip()
    if not body:
        raise ValueError(f"CHANGELOG.md section '## [{version}]' is empty")
    return f"Tamlinux {version} version notes\n\n{wrap_version_notes(body)}\n"


def cache_key(*parts):
    return hashlib.sha256("\0".join(parts).encode()).hexdigest()[:16]


def prune_cache(comp_dir, keep=CACHE_KEEP):
    entries = []
    for entry in comp_dir.iterdir():
        if not entry.name.startswith(".") and entry.is_dir() and not entry.is_symlink():
            entries.append((entry.stat().st_mtime_ns, entry))
    entries.sort(key=lambda item: item[0], reverse=True)
    for _, stale in entries[keep:]:
        shutil.rmtree(stale, ignore_errors=True)


def ensure_cached(cache_root, component, key, builder):
    comp_dir = cache_root / component
    comp_dir.mkdir(parents=True, exist_ok=True)
    target = comp_dir / key
    if target.is_dir() and not target.is_symlink():
        os.utime(target, None)
        prune_cache(comp_dir)
        return target, True
    tmp_dir = Path(tempfile.mkdtemp(prefix=".tmp-", dir=comp_dir))
    try:
        output = builder(tmp_dir, target)
        try:
            output.rename(target)
        except OSError:
            if not target.is_dir():
                raise
    finally:
        if tmp_dir.exists():
            shutil.rmtree(tmp_dir, ignore_errors=True)
    os.utime(target, None)
    prune_cache(comp_dir)
    return target, False


def clone_tree(source, destination):
    for root, dirs, files in os.walk(source):
        rel_root = Path(root).relative_to(source)
        target_dir = destination / rel_root
        target_dir.mkdir(mode=0o755, parents=True, exist_ok=True)
        for name in dirs:
            d = target_dir / name
            d.mkdir(mode=0o755, exist_ok=True)
            os.chmod(d, 0o755)
        for name in files:
            src_file = Path(root) / name
            dst_file = target_dir / name
            if dst_file.exists() or dst_file.is_symlink():
                raise ValueError(f"component staging collision at {rel_root / name}")
            info = src_file.lstat()
            if not stat.S_ISREG(info.st_mode):
                raise ValueError(f"unexpected non-regular file in cache: {src_file}")
            mode = stat.S_IMODE(info.st_mode)
            fd = os.open(dst_file, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
            try:
                with src_file.open("rb") as incoming, os.fdopen(fd, "wb") as outgoing:
                    _clone_or_copy(incoming, outgoing)
                    os.fchmod(outgoing.fileno(), mode)
            except BaseException:
                dst_file.unlink(missing_ok=True)
                raise


def build(repos, work, cultivar_repo=None, cultivar_ref="HEAD", cultivar=None):
    if os.geteuid() == 0:
        raise ValueError("run build as your regular user")
    problems = build_problems(BUILD_ENV)
    if problems:
        raise ValueError("missing build prerequisites:\n  " + "\n  ".join(problems))
    repos = Path(repos).resolve()
    c_repo = cultivar_repo_path(repos, cultivar_repo)
    pins = revisions(repos, c_repo, cultivar_ref, cultivar=cultivar)
    version = git(c_repo, "show", f"{pins['tamlinux']}:VERSION").decode().strip()
    cultivar = git(c_repo, "show", f"{pins['tamlinux']}:CULTIVAR").decode().strip()
    changelog = git(c_repo, "show", f"{pins['tamlinux']}:CHANGELOG.md").decode()
    notes_text = render_version_notes(changelog, version)

    arch = os.uname().machine
    work.mkdir(parents=True, exist_ok=True)
    cache_root = work / "cache"
    cache_root.mkdir(exist_ok=True)
    jobs = f"-j{os.cpu_count() or 2}"
    hits = []
    built = []

    def record(name, hit):
        (hits if hit else built).append(name)

    def make_env(build_root, library=None):
        home = build_root / "home"
        home.mkdir(exist_ok=True)
        env = BUILD_ENV | {
            "HOME": str(home),
            "GIT_CEILING_DIRECTORIES": str(build_root),
        }
        if library is not None:
            env["PKG_CONFIG_PATH"] = str(library / "lib/pkgconfig")
        return env

    def run_make(src_dir, env, *args):
        subprocess.run(["/usr/bin/make", "-C", src_dir, jobs, *args], env=env, check=True)

    # 1. Build or reuse libtam.
    libtam_key = cache_key(CACHE_SCHEMA, "libtam", pins["libtam"], arch)

    def build_libtam(tmp_dir, target):
        src_dir = tmp_dir / "src"
        dest_root = tmp_dir / "dest"
        snapshot(repos / "libtam", pins["libtam"], src_dir, BUILD_ENV)
        run_make(src_dir, make_env(tmp_dir), "install", "install-dbus", "install-display", "install-session",
                 f"PREFIX={target}", f"DESTDIR={dest_root}")
        return dest_root / str(target).lstrip("/")

    library, hit = ensure_cached(cache_root, "libtam", libtam_key, build_libtam)
    record("libtam", hit)

    link = f"LIBTAM_PREFIX={library}"
    private = "/" + PAYLOAD_CURRENT
    component_trees = []

    # 2. Build or reuse tam-atom.
    atom_key = cache_key(CACHE_SCHEMA, "tam-atom", pins["tam-atom"], libtam_key, arch, PAYLOAD_CURRENT)

    def build_atom(tmp_dir, _target):
        src_dir = tmp_dir / "src"
        dest = tmp_dir / "dest"
        snapshot(repos / "tam-atom", pins["tam-atom"], src_dir, BUILD_ENV)
        run_make(src_dir, make_env(tmp_dir, library), "install",
                 f"PREFIX={private}", f"DESTDIR={dest}", link)
        return dest

    atom_tree, hit = ensure_cached(cache_root, "tam-atom", atom_key, build_atom)
    record("tam-atom", hit)
    component_trees.append(atom_tree)

    # 3. Build or reuse tam-stem + cultivar layout + cultivar identity/notes from tamlinux.
    layout_hashes = (
        hashlib.sha256(Path(__file__).with_name("layout.py").read_bytes()).hexdigest(),
        hashlib.sha256(Path(__file__).with_name("session_settings.py").read_bytes()).hexdigest(),
    )
    stem_key = cache_key(
        CACHE_SCHEMA, "tam-stem", pins["tam-stem"], pins["tamlinux"],
        libtam_key, atom_key, arch, PAYLOAD_CURRENT, *layout_hashes,
    )

    def build_stem(tmp_dir, _target):
        src_dir = tmp_dir / "src"
        dest = tmp_dir / "dest"
        dest.mkdir()
        snapshot(repos / "tam-stem", pins["tam-stem"], src_dir, BUILD_ENV)
        env = make_env(tmp_dir, library)
        run_make(
            src_dir, env, "install",
            f"PREFIX={private}", f"DESTDIR={dest}", link,
            f"CULTIVAR_VERSION={version}", f"CULTIVAR_NAME={cultivar}",
            "TAM_SOURCE_INSTALL=1", f"ATOM_PREFIX={atom_tree / PAYLOAD_CURRENT}",
        )
        arrange_layout(dest, current=private)
        (dest / PAYLOAD_CURRENT / "VERSION").write_text(f"{version}\n")
        (dest / PAYLOAD_CURRENT / "share/tamlinux/version-notes.txt").write_text(notes_text)
        return dest

    stem_tree, hit = ensure_cached(cache_root, "tam-stem", stem_key, build_stem)
    record("tam-stem", hit)
    component_trees.append(stem_tree)

    def install_twig(src, dest, env):
        run_make(src, env, "install", f"PREFIX={private}", f"DESTDIR={dest}", link,
                 f"ATOM_PREFIX={atom_tree / PAYLOAD_CURRENT}")
        # D303: tam-twig installs the graphical session and its commands.
        render_commands(dest / PAYLOAD_CURRENT / "bin", private)
        if has_session(dest, private):
            install_session(dest, private)

    def install_command(src, dest, env):
        run_make(src, env, "install", f"PREFIX={private}", f"DESTDIR={dest}")

    def install_tam_edit(src, dest, env):
        run_make(src, env, "install", f"PREFIX={private}", f"DESTDIR={dest}",
                 f"PKG_CONFIG_PATH={library}/lib/pkgconfig")
        desktop_src = dest / PAYLOAD_CURRENT / "share/applications/tam-edit.desktop"
        if desktop_src.is_file():
            desktop_dst = dest / "usr/share/applications/tamlinux/tam-edit.desktop"
            desktop_dst.parent.mkdir(parents=True, exist_ok=True)
            content = desktop_src.read_text().replace("Exec=tam-edit", "Exec=/usr/bin/tamlinux/tam-edit")
            desktop_dst.write_text(content)
            desktop_dst.chmod(0o644)
            desktop_src.unlink()

    def install_tam_last(src, dest, env):
        run_make(src, env, "install", f"PREFIX={private}", f"DESTDIR={dest}",
                 "TERMINFODIR=/usr/share/terminfo", link)
        client = dest / PAYLOAD_CURRENT / "bin/tam-last-client"
        client.unlink()
        client.write_text('#!/bin/sh\nexec "$(dirname "$0")/tam-last" --client "$@"\n')
        client.chmod(0o755)

    def install_tam_math(src, dest, env):
        run_make(src, env, "install", f"PREFIX={private}", f"DESTDIR={dest}", link,
                 f"ATOM_PREFIX={atom_tree / PAYLOAD_CURRENT}")
        desktop_src = dest / PAYLOAD_CURRENT / "share/applications/tam-math.desktop"
        if desktop_src.is_file():
            desktop_dst = dest / "usr/share/applications/tamlinux/tam-math.desktop"
            desktop_dst.parent.mkdir(parents=True, exist_ok=True)
            content = desktop_src.read_text().replace("Exec=tam-math", "Exec=/usr/bin/tamlinux/tam-math")
            desktop_dst.write_text(content)
            desktop_dst.chmod(0o644)
            desktop_src.unlink()

    def install_tam_bud(src, dest, env):
        alot = src.parent / "tam-alot"
        snapshot(repos / "tam-alot", pins["tam-alot"], alot, BUILD_ENV)
        run_make(src, env, "install-full", f"PREFIX={private}", f"DESTDIR={dest}", link,
                 f"TAM_ALOT_SRC={alot}", f"CULTIVAR_ROOT={private}",
                 f"DATADIR={private}/share/doc/knowledge", f"DOCDIR={private}/share/doc")

    twig = "tam-twig" if "tam-twig" in pins else "tam-dock"
    sibling_specs = (
        ("tam-bud", install_tam_bud),
        ("tam-edit", install_tam_edit),
        ("tam-last", install_tam_last),
        ("tam-clam", lambda src, dest, env: run_make(
            src, env, "install", f"PREFIX={private}", f"DESTDIR={dest}", link,
        )),
        ("tam-pane", lambda src, dest, env: run_make(
            src, env, "install", f"PREFIX={private}", f"DESTDIR={dest}", link, "XWAYLAND=0",
        )),
        ("tam-grid", lambda src, dest, env: run_make(
            src, env, "install", f"PREFIX={private}", f"DESTDIR={dest}", link,
            f"TD_BUILD_ID={pins['tam-grid'][:12]}",
        )),
        ("tam-view", lambda src, dest, env: run_make(
            src, env, "install", f"PREFIX={private}", f"DESTDIR={dest}", link,
        )),
        ("tam-knox", lambda src, dest, env: run_make(
            src, env, "install", f"PREFIX={private}", f"DESTDIR={dest}", link,
        )),
        ("tam-hide", lambda src, dest, env: run_make(
            src, env, "install", f"PREFIX={private}", f"DESTDIR={dest}",
        )),
        ("tam-keys", lambda src, dest, env: run_make(
            src, env, "install", f"PREFIX={private}", f"DESTDIR={dest}", link,
            f"ATOM_PREFIX={atom_tree / PAYLOAD_CURRENT}",
        )),
        ("tam-clif", install_command),
        (twig, install_twig),
        ("tam-dump", install_command),
        ("tam-file", install_command),
        ("tam-ring", lambda src, dest, env: run_make(
            src, env, "install", f"PREFIX={private}", f"DESTDIR={dest}", link,
            f"ATOM_PREFIX={atom_tree / PAYLOAD_CURRENT}",
        )),
        ("tam-math", install_tam_math),
    )

    for comp, runner in sibling_specs:
        dependencies = (libtam_key, atom_key) if comp in (twig, "tam-keys", "tam-ring", "tam-math") else (libtam_key,)
        if comp == "tam-bud":
            dependencies += (pins["tam-alot"],)
        if comp == twig:
            dependencies += layout_hashes
        comp_key = cache_key(CACHE_SCHEMA, comp, pins[comp], *dependencies, arch, PAYLOAD_CURRENT)

        def build_sibling(tmp_dir, _target, _comp=comp, _runner=runner):
            src_dir = tmp_dir / "src"
            dest = tmp_dir / "dest"
            dest.mkdir()
            snapshot(component_checkout(repos, _comp), pins[_comp], src_dir, BUILD_ENV)
            _runner(src_dir, dest, make_env(tmp_dir, library))
            return dest

        comp_tree, hit = ensure_cached(cache_root, comp, comp_key, build_sibling)
        record(comp, hit)
        component_trees.append(comp_tree)

    hit_text = ", ".join(hits) if hits else "none"
    built_text = ", ".join(built) if built else "none"
    print(f"Build cache: hit [{hit_text}]; built [{built_text}]", flush=True)

    with tempfile.TemporaryDirectory(prefix="build-", dir=work) as name:
        build_root = Path(name)
        stage = build_root / "payload"
        stage.mkdir()
        for tree in component_trees:
            clone_tree(tree, stage)
        adopt_component_units(stage, current=private)
        finish_session_units(stage)
        staged_man = stage / PAYLOAD_CURRENT / "share/man"
        if staged_man.is_dir():
            clone_tree(staged_man, stage / "usr/share/man")
            clone_tree(staged_man, stage / PAYLOAD_CURRENT / "share/doc/man")
        receipt = {"version": version, "components": pins, "files": inventory(stage)}
        ready = build_root / "ready"
        ready.mkdir()
        write_json(ready / "manifest.json", receipt)
        digest = hashlib.sha256((ready / "manifest.json").read_bytes()).hexdigest()
        stage.rename(ready / "payload")
        stages = work / "stages"
        stages.mkdir(exist_ok=True)
        destination = stages / digest
        if destination.exists():
            if inventory(destination / "payload") != receipt["files"]:
                raise ValueError("an existing stage differs from its manifest")
        else:
            ready.rename(destination)
        link_path = build_root / "selected"
        link_path.symlink_to(destination.relative_to(work))
        link_path.replace(work / "build")
        print(f"Staged Tamlinux {version} ({cultivar}) in {destination}")
