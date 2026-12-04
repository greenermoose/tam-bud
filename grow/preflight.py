"""Inspect native prerequisites and package ownership without changing the target."""
import os
from pathlib import Path
import platform
import shlex
import shutil
import subprocess

BUILD_COMMANDS = {
    "ar": "binutils", "cc": "gcc", "file": "file", "git": "git",
    "luajit": "luajit", "make": "make",
    "pkg-config": "pkgconf", "python3": "python", "tic": "ncurses",
    "wayland-scanner": "wayland",
}
BUILD_HEADERS = (
    ("dbus-1", "dbus/dbus.h", "dbus"),
    ("libdrm", "drm_mode.h", "libdrm"),
    ("libsystemd", "systemd/sd-device.h", "systemd-libs"),
    ("libpipewire-0.3", "pipewire/pipewire.h", "libpipewire"),
    ("libpng", "png.h", "libpng"),
    ("libcpuid", "libcpuid.h", "libcpuid"),
    ("libarchive", "archive.h", "libarchive"),
    ("ncursesw", "curses.h", "ncurses"),
    ("zlib", "zlib.h", "zlib"),
    ("wayland-server", "wayland-server-core.h", "wayland"),
    ("wayland-client", "wayland-client-core.h", "wayland"),
    ("wayland-protocols", None, "wayland-protocols"),
    ("wlroots-0.20", "wlr/version.h", "wlroots0.20"),
    ("xkbcommon", "xkbcommon/xkbcommon.h", "libxkbcommon"),
    ("elementary", "Elementary.h", "efl"),
    ("ecore-wl2", "Ecore_Wl2.h", "efl"),
    ("json-c", "json-c/json.h", "json-c"),
    ("gio-unix-2.0", "gio/gdesktopappinfo.h", "glib2"),
    (None, "magic.h", "file"),
)

# Source equivalents of the native prerequisites in the workstation recipe.
RUNTIME_COMMANDS = {
    "sh": "bash", "bash": "bash", "env": "coreutils", "python3": "python>=3.12",
    "gum": "gum",
    "dbus-update-activation-environment": "dbus", "jq": "jq",
    "nft": "nftables", "mandb": "man-db", "systemctl": "systemd",
    "systemd-run": "systemd", "busctl": "systemd",
    "grim": "grim", "slurp": "slurp",
    "xdg-terminal-exec": "xdg-terminal-exec",
    "chromium": "chromium", "ffmpeg": "ffmpeg",
    "wl-copy": "wl-clipboard", "wl-paste": "wl-clipboard",
}
RUNTIME_FILES = {
    "usr/share/icons/Adwaita/cursors/left_ptr": "adwaita-cursors",
    "usr/share/fonts/TTF/JetBrainsMonoNerdFont-Regular.ttf": "ttf-jetbrains-mono-nerd",
    "lib64/ld-linux-x86-64.so.2": "glibc", "usr/lib/libc.so.6": "glibc",
    "usr/lib/libm.so.6": "glibc", "usr/lib/libmagic.so.1": "file",
    "usr/lib/libcpuid.so.18": "libcpuid", "usr/lib/libdbus-1.so.3": "dbus",
    "usr/lib/libsystemd.so.0": "systemd-libs", "usr/lib/libz.so.1": "zlib",
    "usr/lib/libncursesw.so.6": "ncurses",
    "usr/lib/libwayland-server.so.0": "wayland",
    "usr/lib/libwlroots-0.20.so": "wlroots0.20",
    "usr/lib/libxkbcommon.so.0": "libxkbcommon",
    "usr/lib/libelementary.so.1": "efl",
    "usr/lib/libecore_wl2.so.1": "efl",
    "usr/lib/libjson-c.so.5": "json-c", "usr/lib/libgio-2.0.so.0": "glib2",
    "usr/lib/xdg-desktop-portal": "xdg-desktop-portal",
    "usr/lib/xdg-desktop-portal-gtk": "xdg-desktop-portal-gtk",
    "usr/lib/libpipewire-0.3.so.0": "libpipewire",
    "usr/lib/libpng16.so.16": "libpng",
}
ARCH_PACKAGES = Path(__file__).resolve().with_name("arch-packages")


def declared_packages(path=ARCH_PACKAGES):
    packages = []
    for raw in path.read_text().splitlines():
        line = raw.split("#", 1)[0].strip()
        if line:
            packages.append(line)
    return packages


def missing_pacman_packages(root, path=ARCH_PACKAGES, *, twig=False):
    if not path.is_file():
        return []
    specs = [spec for spec in declared_packages(path) if not (twig and spec == "wl-clipboard")]
    missing = pacman_query(root, "-T", "--", *specs, missing=specs)
    return [spec.split(">=", 1)[0].split("=", 1)[0] for spec in missing]


def build_problems(env):
    tools = {name: shutil.which(name, path=env["PATH"]) for name in BUILD_COMMANDS}
    problems = [f"{name} (Arch package: {package})" for name, package in BUILD_COMMANDS.items()
                if tools[name] is None]
    for module, header, package in BUILD_HEADERS:
        flags = []
        if module:
            if tools["pkg-config"] is None:
                continue
            probe = subprocess.run([tools["pkg-config"], "--cflags", module],
                                   env=env, capture_output=True, text=True)
            if probe.returncode:
                problems.append(f"pkg-config:{module} (Arch package: {package})")
                continue
            flags = shlex.split(probe.stdout)
        if header and tools["cc"] and subprocess.run(
            [tools["cc"], *flags, "-fsyntax-only", "-x", "c", "-"],
            input=f"#include <{header}>\n", text=True, env=env, capture_output=True,
        ).returncode:
            problems.append(f"header {header} (Arch package: {package})")
    return problems


def pacman_query(root, *args, missing=()):
    db = root / "var/lib/pacman"
    local = db / "local"
    version = local / "ALPM_DB_VERSION"
    if (not local.is_dir() or not os.access(local, os.R_OK | os.X_OK)
            or not version.is_file() or not os.access(version, os.R_OK)):
        raise ValueError(f"cannot read the local Pacman database at {db}")
    result = subprocess.run(
        ["/usr/bin/pacman", "--config", "/dev/null", "--dbpath", db, *args],
        env={"PATH": "/usr/bin", "LC_ALL": "C"}, capture_output=True, text=True,
    )
    lines = result.stdout.splitlines()
    valid = result.returncode == 0 or (
        result.returncode == 127 and lines and set(lines) <= set(missing)
    )
    if not valid or result.stderr:
        detail = result.stderr.strip() or f"query exited with status {result.returncode}"
        raise ValueError(f"cannot query the local Pacman database at {db}: {detail}")
    return lines


def native_file(root, path, mode):
    # A system provider may use symlinks within /usr (for example qs).
    resolved = (root / path).resolve()
    return (resolved.is_relative_to(root / "usr") and resolved.is_file()
            and os.access(resolved, mode))


def runtime_problems(root, *, twig=False):
    release = root / "usr/lib/os-release"
    if (platform.machine() != "x86_64" or not native_file(root, "usr/lib/os-release", os.R_OK)
            or not any(line in ('ID=arch', 'ID="arch"') for line in release.read_text().splitlines())):
        return ["runtime preflight requires x86_64 Arch Linux with systemd"]
    commands = {name: package for name, package in RUNTIME_COMMANDS.items()
                if not (twig and package == "wl-clipboard")}
    requirements = sorted(set(commands.values()) | set(RUNTIME_FILES.values()))
    missing = pacman_query(root, "-T", "--", *requirements, missing=requirements)
    problems = [f"missing Arch package dependency: {package}" for package in missing]
    for name, package in commands.items():
        path = f"usr/bin/{name}"
        if not native_file(root, path, os.X_OK):
            problems.append(f"missing native executable /{path} (Arch package: {package})")
    for path, package in RUNTIME_FILES.items():
        if not native_file(root, path, os.R_OK):
            problems.append(f"missing native file /{path} (Arch package: {package})")
    return problems


def destination_owners(root, destinations):
    paths = {f"/{name}" for name in destinations}
    owners = {}
    for line in pacman_query(root, "-Ql"):
        package, separator, path = line.partition(" ")
        if not separator or not path.startswith("/"):
            raise ValueError(f"unexpected Pacman file listing: {line}")
        if path.rstrip("/") in paths:
            owners.setdefault(path.strip("/"), set()).add(package)
    return owners


def ownership_problems(root, destinations):
    # Listing the database also detects owned files that are absent on disk.
    return sorted(f"source destination /{path} is owned by Arch package {package}"
                  for path, packages in destination_owners(root, destinations).items()
                  for package in packages)
