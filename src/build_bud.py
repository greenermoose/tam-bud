#!/usr/bin/python3 -I
"""Build the rootstock-agnostic tam-bud payload: /usr/bin/tam + /usr/share/doc/tamlinux/."""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BUILD_ENV = {
    "PATH": "/usr/bin:/bin",
    "LC_ALL": "C.UTF-8",
    "PKG_CONFIG_LIBDIR": "/usr/lib/pkgconfig:/usr/share/pkgconfig",
    "GIT_NO_LAZY_FETCH": "1",
}


def read_pins(lock_path):
    pins = {}
    for line in lock_path.read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        name, rev = line.split()
        if not re.fullmatch("[0-9a-f]{40}", rev):
            raise ValueError(f"invalid commit pin: {line}")
        pins[name] = rev
    for req in ("libtam", "tam"):
        if req not in pins:
            raise ValueError(f"missing {req} pin in {lock_path}")
    return pins


def snapshot(repo, revision, target):
    target.mkdir(parents=True)
    with tempfile.TemporaryFile() as archive:
        subprocess.run(["/usr/bin/git", "-C", repo, "archive", revision],
                       stdout=archive, env=BUILD_ENV, check=True)
        archive.seek(0)
        with tarfile.open(fileobj=archive) as tree:
            tree.extractall(target, filter="data")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repos", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()

    repos = args.repos.resolve()
    out = args.out.resolve()
    pins = read_pins(ROOT / "components.lock")
    jobs = f"-j{os.cpu_count() or 2}"

    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)

    with tempfile.TemporaryDirectory(prefix="tam-bud-") as tmp:
        tmp_path = Path(tmp)
        env = BUILD_ENV | {"HOME": str(tmp_path), "GIT_CEILING_DIRECTORIES": str(tmp_path)}

        # 1. Build static libtam.a into a temporary prefix.
        libtam_src = tmp_path / "libtam-src"
        libtam_prefix = tmp_path / "libtam-prefix"
        snapshot(repos / "libtam", pins["libtam"], libtam_src)
        subprocess.run(
            ["/usr/bin/make", "-C", libtam_src, jobs, "install", f"PREFIX={libtam_prefix}"],
            env=env, check=True,
        )

        # 2. Build tam command linked statically against libtam.a.
        tam_src = tmp_path / "tam-src"
        snapshot(repos / "tam", pins["tam"], tam_src)
        subprocess.run(
            [
                "/usr/bin/make", "-C", tam_src, jobs, "command",
                f"LIBTAM_PREFIX={libtam_prefix}",
                "PREFIX=/usr/lib/tamlinux/current",
                "CULTIVAR_ROOT=/usr/lib/tamlinux/current",
                "DATADIR=/usr/lib/tamlinux/current/share/tamlinux/knowledge",
                "DOCDIR=/usr/share/doc/tamlinux",
            ],
            env=env, check=True,
        )

        # 3. Stage the two tam-bud artifacts ONLY: /usr/bin/tam and /usr/share/doc/tamlinux/.
        bin_dir = out / "usr/bin"
        bin_dir.mkdir(parents=True)
        shutil.copy2(tam_src / "build/tam", bin_dir / "tam")
        (bin_dir / "tam").chmod(0o755)

        doc_dir = out / "usr/share/doc/tamlinux"
        doc_dir.mkdir(parents=True)
        knowledge_src = tam_src / "knowledge"
        for raw in (ROOT / "bud-docs.list").read_text().splitlines():
            item = raw.split("#", 1)[0].strip()
            if not item:
                continue
            src = knowledge_src / item
            dst = doc_dir / item
            if src.is_dir():
                shutil.copytree(src, dst)
            elif src.is_file():
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(src, dst)
            else:
                raise ValueError(f"bud-docs.list entry missing from tam/knowledge: {item}")

    print(f"Built tam-bud in {out} (/usr/bin/tam + /usr/share/doc/tamlinux/)")


if __name__ == "__main__":
    main()
