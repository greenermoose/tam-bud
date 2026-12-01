"""End-to-end bare-rootstock lifecycle test for non-pacman tam-bud."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

BUD_ROOT = Path(__file__).resolve().parents[1]
REPOS = BUD_ROOT.parent
sys.path.insert(0, str(REPOS / "tamlinux/src/desktop/source-install"))
from transaction import Installation, PAYLOAD_CURRENT, inventory, write_json  # noqa: E402


class TamBudLifecycleTests(unittest.TestCase):
    def test_bare_rootstock_bud_grow_upgrade_rollback_uninstall(self):
        old_umask = os.umask(0o022)
        self.addCleanup(os.umask, old_umask)
        with tempfile.TemporaryDirectory() as tmp:
            scratch = Path(tmp)
            root = scratch / "root"
            root.mkdir()

            # 1. Install tam-bud into a bare rootstock (no pacman!).
            subprocess.run(
                ["/usr/bin/make", "-C", str(BUD_ROOT), "install",
                 f"REPOS={REPOS}", f"DESTDIR={root}"],
                check=True, stdout=subprocess.PIPE,
            )

            # Verify ONLY /usr/bin/tam + /usr/share/doc/tamlinux/ exist, and zero /usr/lib/libtam*.
            installed_top = sorted(p.relative_to(root).as_posix() for p in root.rglob("*") if p.is_file())
            self.assertIn("usr/bin/tam", installed_top)
            self.assertTrue(any(p.startswith("usr/share/doc/tamlinux/") for p in installed_top))
            self.assertFalse(any("libtam" in p for p in installed_top))
            for p in installed_top:
                self.assertTrue(
                    p == "usr/bin/tam" or p.startswith("usr/share/doc/tamlinux/"),
                    f"unexpected bud file: {p}",
                )

            # 2. Read bud docs immediately from /usr/share/doc/tamlinux/ using the bud binary.
            tam_bin = root / "usr/bin/tam"
            bud_docs = root / "usr/share/doc/tamlinux"
            env = {
                "PATH": "/usr/bin:/bin",
                "HOME": str(scratch / "home"),
                "TAM_KNOWLEDGE_DIR": str(bud_docs),
            }
            (scratch / "home").mkdir()
            hi_out = subprocess.check_output([str(tam_bin), "hi", "--pipe"], env=env, text=True)
            self.assertTrue(len(hi_out.strip()) > 20, hi_out)
            show_out = subprocess.check_output([str(tam_bin), "show", "--pipe"], env=env, text=True)
            self.assertTrue(len(show_out.strip()) > 20, show_out)

            # 3. Grow a Tamlinux scion (v1) over tam-bud into /usr/lib/tamlinux/.
            system = Installation(root)

            tam_bytes = tam_bin.read_bytes()

            def make_stage(version, hello_text):
                stage = scratch / f"stage-{version}"
                payload = stage / "payload"
                cdir = payload / PAYLOAD_CURRENT
                (cdir / "bin").mkdir(parents=True)
                (cdir / "bin/tam").write_bytes(tam_bytes)
                (cdir / "bin/tam").chmod(0o755)
                (cdir / "bin/tam-hello").write_text(f"#!/bin/sh\necho {hello_text}\n")
                (cdir / "bin/tam-hello").chmod(0o755)
                (cdir / "VERSION").write_text(f"{version}\n")
                (cdir / "share/doc").mkdir(parents=True)
                (cdir / "share/doc/index.html").write_text(f"<h1>Scion {version}</h1>\n")
                (payload / "etc/profile.d").mkdir(parents=True)
                (payload / "etc/profile.d/tamlinux.sh").write_text("# profile\n")
                manifest = stage / "manifest.json"
                write_json(manifest, {"version": version, "files": inventory(payload)})
                digest = hashlib.sha256(manifest.read_bytes()).hexdigest()
                return stage, digest

            stage1, d1 = make_stage("0.6.36", "from-0.6.36")
            with system.locked():
                system.retain(stage1, d1)
                system.start(None, d1)

            # Verify /usr/bin/tam, /usr/bin/tamlinux, /usr/share/doc/tamlinux became symlinks!
            self.assertTrue((root / "usr/bin/tam").is_symlink())
            self.assertTrue((root / "usr/bin/tamlinux").is_symlink())
            self.assertTrue((root / "usr/share/doc/tamlinux").is_symlink())

            # Verify tam run works against the grown cultivar bin directory.
            run_out = subprocess.check_output(
                [str(root / PAYLOAD_CURRENT / "bin/tam"), "run", "tam-hello"],
                env=env | {"TAM_CULTIVAR_BIN": str(root / PAYLOAD_CURRENT / "bin")},
                text=True,
            )
            self.assertEqual(run_out.strip(), "from-0.6.36")

            # 4. Upgrade to v2, then time rollback to v1 (must be fast symlink swap).
            stage2, d2 = make_stage("0.6.37", "from-0.6.37")
            with system.locked():
                system.retain(stage2, d2)
                system.start(d1, d2)
                t0 = time.monotonic()
                system.start(d2, d1)
                elapsed_ms = (time.monotonic() - t0) * 1000.0
            self.assertLess(elapsed_ms, 500.0, f"rollback took {elapsed_ms:.1f} ms")
            self.assertEqual((root / PAYLOAD_CURRENT / "VERSION").read_text().strip(), "0.6.36")

            # 5. Uninstall scion cleanly, then reinstall bud and verify tam uninstall --self.
            with system.locked():
                system.uninstall()
            self.assertFalse((root / "usr/bin/tam").exists())
            self.assertFalse((root / "usr/bin/tamlinux").exists())
            self.assertFalse((root / "usr/share/doc/tamlinux").exists())
            self.assertFalse((root / "etc/profile.d/tamlinux.sh").exists())

            # Reinstall bud and self-uninstall using `tam uninstall --self --root`.
            subprocess.run(
                ["/usr/bin/make", "-C", str(BUD_ROOT), "install",
                 f"REPOS={REPOS}", f"DESTDIR={root}"],
                check=True, stdout=subprocess.PIPE,
            )
            subprocess.run(
                [str(root / "usr/bin/tam"), "uninstall", "--self", "--root", str(root)],
                check=True,
            )
            self.assertFalse((root / "usr/bin/tam").exists())
            self.assertFalse((root / "usr/share/doc/tamlinux").exists())


if __name__ == "__main__":
    unittest.main()
