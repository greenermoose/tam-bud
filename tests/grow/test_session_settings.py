"""Exercise source session preparation with isolated user and system paths."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from build import COMPONENTS, revisions
from session_settings import PORTALS, REQUIRED, STOCK_WLR, SessionSettings, run_cli
from transaction import Installation, PAYLOAD_CURRENT, inventory, write_json

BUD_ROOT = Path(__file__).resolve().parents[2]
GROW_DIR = BUD_ROOT / "grow"
STEM_ROOT = BUD_ROOT.parent / "tam-stem"
SESSION_HELPER = "share/tamlinux/session/session_settings.py"


def source_fixture(stage):
    runtime = stage / "payload" / PAYLOAD_CURRENT
    session = runtime / SESSION_HELPER
    session.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(GROW_DIR / "session_settings.py", session)
    defaults = runtime / "defaults/home/.config"
    for relative, text in zip(REQUIRED, (
        'local code, err = tp.read_file("/usr/lib/tamlinux/current/share/tamlinux/session/tam-pane.lua")\n'
        'assert(code, err)\n'
        'assert(load(code, "@/usr/lib/tamlinux/current/share/tamlinux/session/tam-pane.lua", "t"))()\n',
        '[preferred]\ndefault=gtk\norg.freedesktop.impl.portal.ScreenCast=wlr\n'
        'org.freedesktop.impl.portal.Screenshot=wlr\norg.freedesktop.impl.portal.FileChooser=gtk\n'
        'org.freedesktop.impl.portal.Inhibit=none\n',
        '. /usr/lib/tamlinux/current/share/tamlinux/session/uwsm-env\n',
    ), strict=True):
        path = defaults / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
    shutil.copytree(STEM_ROOT / "src/desktop/user-defaults", runtime / "share/tamlinux/user-defaults")
    for path in runtime.rglob("*"):
        if path.is_file():
            path.chmod(0o644)


def local_make_install(base, root, stage):
    """Verify the public Make entry with a complete, disposable lock."""
    base.mkdir()
    checkout = base / "tamlinux"
    checkout.mkdir()
    bud_checkout = base / "tam-bud"
    rules = bud_checkout / "grow"
    rules.mkdir(parents=True)
    shutil.copyfile(BUD_ROOT / "Makefile", bud_checkout / "Makefile")
    for file in ("main.py", "build.py", "layout.py", "transaction.py", "preflight.py",
                 "session_settings.py", "source_snapshot.py"):
        shutil.copyfile(GROW_DIR / file, rules / file)

    def commit(directory):
        def git(*args):
            return subprocess.check_output(["/usr/bin/git", "-C", directory, "-c",
                                            "user.name=Test", "-c", "user.email=test@example.invalid",
                                            "-c", "commit.gpgsign=false", *args], text=True).strip()
        git("init", "--quiet")
        git("add", "--all")
        git("commit", "--quiet", "--allow-empty", "-m", "Fixture")
        return git("rev-parse", "HEAD")

    commits = {}
    for name in COMPONENTS:
        (base / name).mkdir(exist_ok=True)
        commits[name] = commit(base / name)
    write_json(base / "tam-bud/source-build.json",
               {"tam_alot_revision": commits["tam-alot"]})
    commits["tam-bud"] = commit(base / "tam-bud")
    (checkout / "components.lock").write_text("".join(f"{name} {rev}\n" for name, rev in commits.items()))
    commits["tamlinux"] = commit(checkout)
    twig_pin = commits["tam-twig"]
    legacy = (checkout / "components.lock").read_text().replace("tam-twig ", "tam-dock ")
    (checkout / "components.lock").write_text(legacy)
    prior = commit(checkout)
    assert revisions(base, checkout, prior)["tam-dock"] == twig_pin
    (checkout / "components.lock").write_text(legacy + f"tam-twig {twig_pin}\n")
    duplicate = commit(checkout)
    with unittest.TestCase().assertRaisesRegex(ValueError, "exactly one"):
        revisions(base, checkout, duplicate)
    (checkout / "components.lock").write_text(legacy.replace("tam-dock ", "tam-twig "))
    commits["tamlinux"] = commit(checkout)
    bin_dir = stage / "payload" / PAYLOAD_CURRENT / "bin"
    bin_dir.mkdir(exist_ok=True)
    for command in ("tam-copy", "tam-paste", "wl-copy", "wl-paste"):
        fixture = bin_dir / command
        fixture.write_text("#!/bin/sh\nexit 0\n")
        fixture.chmod(0o755)
    manifest = stage / "manifest.json"
    write_json(manifest, {"version": stage.name, "components": commits, "files": inventory(stage / "payload")})
    digest = hashlib.sha256(manifest.read_bytes()).hexdigest()
    build = base / "build"
    (build / "stages").mkdir(parents=True)
    stage.rename(build / "stages" / digest)
    (build / "build").symlink_to(build / "stages" / digest)
    subprocess.run(["/usr/bin/make", "grow-install", f"REPOS={base}", f"SOURCE_ROOT={root}", f"GROW_WORK={build}"],
                   cwd=bud_checkout, check=True, stdout=subprocess.PIPE)
    return digest


class SourceSessionTests(unittest.TestCase):
    def test_clean_make_install_and_retry_reload(self):
        with tempfile.TemporaryDirectory() as temp:
            base = Path(temp)
            home = base / "home"
            home.mkdir()
            config = home / "settings"
            config.mkdir()
            shell = home / ".bashrc"
            shell.write_text("# existing shell setup\n")
            flags = config / "chromium-flags.conf"
            flags.symlink_to(home / "external-flags")
            root = base / "root"
            root.mkdir()
            stage = base / "first"
            source_fixture(stage)
            system = Installation(root)
            local_make_install(base / "clones", root, stage)
            env = {"HOME": str(home), "XDG_CONFIG_HOME": str(config)}
            with patch.dict(os.environ, env, clear=True):
                defaults = system.runtime / "defaults/home"
                settings = SessionSettings()
                with patch("session_settings.reload_units", side_effect=subprocess.CalledProcessError(1, "reload")):
                    with self.assertRaises(subprocess.CalledProcessError):
                        settings.ready(defaults, system.active, system.pending)
                with patch("session_settings.reload_units") as reload_units:
                    settings.ready(defaults, system.active, system.pending)
                    settings.ready(defaults, system.active, system.pending)
                reload_units.assert_called_once()
                self.assertTrue(flags.is_symlink())
                self.assertEqual(shell.read_text().count("# existing shell setup"), 1)
                self.assertEqual(shell.read_text().count("# >>> tamlinux env >>>"), 1)
                self.assertEqual((config / REQUIRED[0]).stat().st_uid, os.getuid())
                write_json(system.pending, {"test": True})
                with self.assertRaisesRegex(ValueError, "installation is incomplete"):
                    settings.ready(defaults, system.active, system.pending)

    def test_native_portal_retires_stock_user_preference_and_rollback_recreates_it(self):
        with tempfile.TemporaryDirectory() as temp:
            base = Path(temp)
            home = base / "home"
            home.mkdir()
            config = home / ".config"
            old = base / "old"
            current = base / "current"
            source_fixture(old)
            source_fixture(current)
            old_defaults = old / "payload" / PAYLOAD_CURRENT / "defaults/home"
            new_runtime = current / "payload" / PAYLOAD_CURRENT
            new_defaults = new_runtime / "defaults/home"
            (new_defaults / ".config" / PORTALS).unlink()
            (new_runtime / "bin").mkdir()
            (new_runtime / "bin/xdg-desktop-portal-tamlinux").touch()
            active = base / "active.json"
            pending = base / "pending.json"
            with patch.dict(os.environ, {"HOME": str(home)}, clear=True), \
                    patch("session_settings.reload_units"):
                settings = SessionSettings()
                write_json(active, {"current": "a" * 64})
                settings.ready(old_defaults, active, pending)
                preference = config / PORTALS
                self.assertEqual(preference.read_bytes(), STOCK_WLR)
                write_json(active, {"current": "b" * 64})
                settings.ready(new_defaults, active, pending)
                settings.ready(new_defaults, active, pending)
                self.assertFalse(preference.exists())
                write_json(active, {"current": "a" * 64})
                settings.ready(old_defaults, active, pending)
                self.assertEqual(preference.read_bytes(), STOCK_WLR)
                custom = STOCK_WLR.replace(b"default=gtk", b"default=custom")
                preference.write_bytes(custom)
                write_json(active, {"current": "b" * 64})
                settings.ready(new_defaults, active, pending)
                self.assertEqual(preference.read_bytes(), custom)

    def test_pane_requires_native_settings_and_preserves_legacy_user_files(self):
        with tempfile.TemporaryDirectory() as temp:
            base = Path(temp)
            home = base / "home"
            home.mkdir()
            config = home / "settings"
            config.mkdir()
            root = base / "root"
            root.mkdir()
            stage = base / "first"
            source_fixture(stage)
            system = Installation(root)
            local_make_install(base / "clones", root, stage)
            env = {"HOME": str(home), "XDG_CONFIG_HOME": str(config)}
            with patch.dict(os.environ, env, clear=True), patch("session_settings.reload_units"):
                defaults = system.runtime / "defaults/home"
                settings = SessionSettings()
                settings.ready(defaults, system.active, system.pending, session="pane")
                pane_cfg = config / "tamlinux/session/tam-pane.lua"
                legacy = pane_cfg.with_name("hyprland.lua")
                legacy.write_text("personal configuration")
                pane_cfg.write_text("")
                with self.assertRaisesRegex(ValueError, "tam-pane.lua"):
                    settings.ready(defaults, system.active, system.pending, session="pane")
                self.assertEqual(legacy.read_text(), "personal configuration")

    def test_run_cli_accepts_optional_session_flag(self):
        for flag, expected in (([], None), (["--session", "pane"], "pane")):
            with self.subTest(flag=flag), patch.object(SessionSettings, "ready") as ready, \
                    patch("session_settings.SessionSettings.__init__", return_value=None):
                run_cli(flag)
            self.assertEqual(ready.call_args.kwargs["session"], expected)
        for bad in (["--session"], ["--session", "hyprland"], ["--session", "sway"], ["--unknown"]):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                run_cli(bad)
