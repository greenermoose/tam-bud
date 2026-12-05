#!/usr/bin/python3 -I
"""Build, preflight, grow, verify, roll back, and uninstall a Tamlinux scion."""
import argparse
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from build import (
    BUILD_ENV, build, cultivar_repo_path, locked_components, resolve_cultivar_ref, revisions,
)
from preflight import (
    build_problems, cultivar_dependencies, cultivar_rootstock_problems,
    missing_pacman_packages, runtime_problems,
)
from transaction import Installation, read_json, verified_stage


def selected_stage(work, repos, cultivar_repo=None, cultivar_ref="HEAD", cultivar=None):
    stage = (work / "build").resolve(strict=True)
    if stage.parent != work / "stages":
        raise ValueError("selected stage is outside the build directory")
    digest = stage.name
    receipt = verified_stage(stage, digest)
    if receipt["components"] != revisions(repos, cultivar_repo, cultivar_ref, cultivar=cultivar):
        raise ValueError("run build before installing the selected revisions")
    return stage, digest, receipt


def requested_cultivar(repos, cultivar_repo, cultivar_ref, cultivar):
    checkout = cultivar_repo_path(repos, cultivar_repo)
    if not (checkout / ".git").exists():
        return None, None
    product = resolve_cultivar_ref(checkout, cultivar_ref=cultivar_ref, cultivar=cultivar)
    return checkout, product


def requested_pins(repos, cultivar_repo, cultivar_ref, cultivar):
    checkout, product = requested_cultivar(repos, cultivar_repo, cultivar_ref, cultivar)
    if checkout is None:
        return {}
    return locked_components(checkout, product)


def do_preflight(work, repos, root, cultivar_repo=None, cultivar_ref="HEAD", cultivar=None):
    problems = build_problems(BUILD_ENV)
    checkout, product = requested_cultivar(repos, cultivar_repo, cultivar_ref, cultivar)
    packages = None
    if checkout is not None:
        problems.extend(cultivar_rootstock_problems(checkout, product))
        packages = cultivar_dependencies(checkout, product)
    selection = work / "build"
    if selection.exists() or selection.is_symlink():
        _, _, receipt = selected_stage(work, repos, cultivar_repo, cultivar_ref, cultivar=cultivar)
        pins = receipt["components"]
        files = receipt["files"]
        system = Installation(root)
        try:
            system.check_ownership(files)
        except ValueError as error:
            problems.extend(str(error).splitlines())
    else:
        pins = locked_components(checkout, product) if checkout is not None else {}
    twig = "tam-twig" in pins
    problems.extend(runtime_problems(root, twig=twig))
    if problems:
        hint = ""
        try:
            missing = missing_pacman_packages(root, twig=twig, packages=packages)
        except ValueError:
            missing = []
        if missing:
            hint = "\nInstall missing Arch packages with:\n  pacman -S --needed " + " ".join(missing)
        raise ValueError("preflight found problems:\n  " + "\n  ".join(problems) + hint)
    print("Native build and runtime prerequisites passed.")
    if selection.exists():
        print("Destination ownership checks passed for the selected stage.")
    else:
        print("Run tam grow build to stage the files, then repeat preflight to check destination ownership.")


def do_deps(root, apply_install=False, *, twig=False, packages=None):
    missing = missing_pacman_packages(root, twig=twig, packages=packages)
    if not missing:
        print("All declared rootstock ecosystem packages are installed.")
        return
    if not apply_install:
        print("Missing rootstock ecosystem packages:")
        print("  " + " ".join(missing))
        print("Install with:")
        print("  pkexec /usr/bin/pacman -S --needed " + " ".join(missing))
        return
    if root != Path("/"):
        raise ValueError("--apply only installs packages on the live root /")
    cmd = ["/usr/bin/pacman", "-S", "--needed", "--", *missing]
    if os.geteuid() != 0:
        cmd = ["/usr/bin/pkexec", *cmd]
    subprocess.run(cmd, check=True)


def do_status(root):
    system = Installation(root)
    active = system.current()
    current = active.get("current")
    previous = active.get("previous")
    if not current:
        print("No active Tamlinux scion installed.")
        return
    manifest = read_json(system.manifest_path(current)) or {}
    version = manifest.get("version", "unknown")
    print(f"Active scion:   Tamlinux {version}")
    print(f"Active digest:  {current}")
    print(f"Rollback to:    {previous or 'none'}")
    versions_dir = root / "usr/lib/tamlinux/versions"
    if versions_dir.is_dir():
        retained = sorted(p.name for p in versions_dir.iterdir() if p.is_dir())
        print(f"Retained trees: {', '.join(d[:12] for d in retained) or 'none'}")


def rollback_command(installer, root, target, euid=None):
    euid = os.geteuid() if euid is None else euid
    cmd = ["/usr/bin/python3", "-I", "-B", str(installer), "rollback", "--digest", target, "--root", str(root)]
    if root == Path("/"):
        cmd.append("--live-recovery")
        if euid != 0:
            cmd = ["/usr/bin/pkexec", *cmd]
    return cmd


def uninstall_command(installer, root, euid=None):
    euid = os.geteuid() if euid is None else euid
    cmd = ["/usr/bin/python3", "-I", "-B", str(installer), "uninstall", "--root", str(root)]
    if root == Path("/"):
        cmd.append("--live-recovery")
        if euid != 0:
            cmd = ["/usr/bin/pkexec", *cmd]
    return cmd


def install_live_stage(installer, stage, digest, parent_dir=Path("/root")):
    preview_raw = subprocess.check_output(
        ["/usr/bin/python3", "-I", "-B", str(installer), "preview",
         "--stage", str(stage), "--digest", digest, "--root", "/"],
        text=True,
    )
    preview = json.loads(preview_raw)
    op = Path(tempfile.mkdtemp(prefix="tam-grow-", dir=str(parent_dir)))
    try:
        os.chmod(op, 0o700)
        staged_copy = op / digest
        shutil.copytree(stage, staged_copy, symlinks=False)
        os.chmod(staged_copy, 0o755)
        for entry in staged_copy.rglob("*"):
            st = entry.lstat()
            os.chmod(entry, stat.S_IMODE(st.st_mode) & ~0o022)
        plan_path = op / "plan.json"
        plan = {"host": os.uname().nodename, "target": preview}
        plan_path.write_text(json.dumps(plan, sort_keys=True) + "\n")
        os.chmod(plan_path, 0o600)
        subprocess.run(
            ["/usr/bin/python3", "-I", "-B", str(installer), "install", "--plan", str(plan_path)],
            check=True,
        )
    finally:
        shutil.rmtree(op, ignore_errors=True)


def apply_stage(installer, stage, digest, root):
    if root != Path("/"):
        subprocess.run(
            ["/usr/bin/python3", "-I", "-B", str(installer), "install",
             "--stage", str(stage), "--digest", digest, "--root", str(root)],
            check=True,
        )
        return
    if os.geteuid() != 0:
        script = Path(__file__).resolve()
        subprocess.run(
            ["/usr/bin/pkexec", "/usr/bin/python3", "-I", "-B", str(script),
             "install", "--stage", str(stage), "--digest", digest, "--root", "/"],
            check=True,
        )
        return
    install_live_stage(installer, stage, digest)


def do_rollback(root, digest=None):
    system = Installation(root)
    active = system.current()
    current = active.get("current")
    target = digest or active.get("previous")
    if not current:
        raise ValueError("no active Tamlinux scion to roll back")
    if not target:
        raise ValueError("no previous cultivar digest recorded for rollback")
    if target == current:
        print(f"Already at digest {current}.")
        return
    installer = Path(__file__).resolve().with_name("transaction.py")
    subprocess.run(rollback_command(installer, root, target), check=True)


def do_uninstall(root):
    installer = Path(__file__).resolve().with_name("transaction.py")
    subprocess.run(uninstall_command(installer, root), check=True)


def do_grow(work, repos, root, cultivar_repo=None, cultivar_ref="HEAD", cultivar=None):
    """Install a Tamlinux scion on the host: preflight -> build -> apply -> verify."""
    do_preflight(work, repos, root, cultivar_repo, cultivar_ref, cultivar=cultivar)
    build(repos, work, cultivar_repo, cultivar_ref, cultivar=cultivar)
    do_preflight(work, repos, root, cultivar_repo, cultivar_ref, cultivar=cultivar)
    stage, digest, _ = selected_stage(work, repos, cultivar_repo, cultivar_ref, cultivar=cultivar)
    installer = Path(__file__).resolve().with_name("transaction.py")
    apply_stage(installer, stage, digest, root)
    if root != Path("/") or os.geteuid() != 0:
        from verify import verify_root
        problems = verify_root(root)
        if problems:
            raise ValueError("post-install verification failed:\n  " + "\n  ".join(problems))
        print("Tamlinux scion verification passed.")


def main(argv=None):
    os.umask(0o022)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "action",
        nargs="?",
        default="grow",
        choices=["grow", "preflight", "check", "deps", "build", "delivery", "install", "apply", "rollback", "uninstall", "verify", "status", "chop"],
    )
    parser.add_argument("--work", type=Path, default=Path("/tmp/tam-bud-grow"))
    parser.add_argument("--repos", type=Path, default=Path(".."))
    parser.add_argument("--cultivar-repo", type=Path)
    parser.add_argument("--cultivar-ref", default="HEAD")
    parser.add_argument("--cultivar", metavar="NAME_OR_VERSION",
                        help="install a specific cultivar by name or version number instead of the current cultivar")
    parser.add_argument("--root", type=Path)
    parser.add_argument("--stage", type=Path)
    parser.add_argument("--digest")
    parser.add_argument("--apply", action="store_true", dest="apply_deps")
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--snapshot-db", type=Path)
    parser.add_argument("--keep", action="append", default=[])
    parser.add_argument("--self", action="store_true", dest="remove_self")
    parser.add_argument("--archive-user-config", action="store_true")
    parser.add_argument("--user-home", type=Path)
    parser.add_argument("--no-snapshot", action="store_true")
    parser.add_argument("--json", action="store_true", dest="json_output")
    args = parser.parse_args(argv)

    action = "preflight" if args.action == "check" else "install" if args.action == "apply" else args.action
    root = (args.root or Path("/")).resolve(strict=True)

    if action == "grow":
        do_grow(args.work.resolve(), args.repos.resolve(), root,
                args.cultivar_repo, args.cultivar_ref, cultivar=args.cultivar)
    elif action == "build":
        build(args.repos.resolve(), args.work.resolve(), args.cultivar_repo,
              args.cultivar_ref, cultivar=args.cultivar)
    elif action == "preflight":
        do_preflight(args.work.resolve(), args.repos.resolve(), root,
                     args.cultivar_repo, args.cultivar_ref, cultivar=args.cultivar)
    elif action == "deps":
        checkout, product = requested_cultivar(
            args.repos.resolve(), args.cultivar_repo, args.cultivar_ref, args.cultivar,
        )
        packages = None
        pins = {}
        if checkout is not None:
            rs_problems = cultivar_rootstock_problems(checkout, product)
            if rs_problems:
                raise ValueError("; ".join(rs_problems))
            packages = cultivar_dependencies(checkout, product)
            pins = locked_components(checkout, product)
        do_deps(root, apply_install=args.apply_deps, twig="tam-twig" in pins, packages=packages)
    elif action == "status":
        do_status(root)
    elif action == "rollback":
        do_rollback(root, args.digest)
    elif action == "uninstall":
        do_uninstall(root)
    elif action == "verify":
        from verify import verify_root
        if root == Path("/") and os.geteuid() == 0:
            raise ValueError("run verify as your regular user, not root")
        problems = verify_root(root)
        if problems:
            raise ValueError("post-install verification failed:\n  " + "\n  ".join(problems))
        print("Tamlinux scion verification passed (permissions, cursor, version notes, terminal, browser, user units, prerequisites).")
    elif action == "delivery":
        _, _, receipt = selected_stage(args.work.resolve(), args.repos.resolve(),
                                       args.cultivar_repo, args.cultivar_ref, cultivar=args.cultivar)
        print(json.dumps({
            "format": 1,
            "backend": "source-install",
            "rootstock": "arch-systemd",
            "version": receipt["version"],
            "components": receipt["components"],
        }, sort_keys=True))
    elif action == "chop":
        from chop import apply_chop, format_plan, plan_chop
        if args.apply_deps and root == Path("/") and os.geteuid() != 0:
            script = Path(__file__).resolve()
            cmd = ["/usr/bin/pkexec", "/usr/bin/python3", "-I", "-B", str(script), "chop", "--apply"]
            if args.baseline is not None:
                cmd.extend(["--baseline", str(args.baseline.resolve())])
            if args.snapshot_db is not None:
                cmd.extend(["--snapshot-db", str(args.snapshot_db.resolve())])
            for pkg in args.keep:
                cmd.extend(["--keep", pkg])
            if args.remove_self:
                cmd.append("--self")
            if args.archive_user_config:
                cmd.append("--archive-user-config")
            if args.user_home is not None:
                cmd.extend(["--user-home", str(args.user_home.resolve())])
            if args.no_snapshot:
                cmd.append("--no-snapshot")
            if args.json_output:
                cmd.append("--json")
            subprocess.run(cmd, check=True)
            return
        chop_cultivar_repo = None
        if args.cultivar_repo is not None:
            chop_cultivar_repo = args.cultivar_repo.resolve()
        elif (args.repos.resolve() / "tamlinux" / ".git").exists():
            chop_cultivar_repo = args.repos.resolve() / "tamlinux"
        if args.apply_deps:
            result = apply_chop(
                root,
                baseline=args.baseline,
                snapshot_db=args.snapshot_db,
                cultivar_repo=chop_cultivar_repo,
                cultivar_ref=args.cultivar_ref,
                extra_keep=args.keep,
                remove_self=args.remove_self,
                archive_user_config=args.archive_user_config,
                user_home=args.user_home,
                no_snapshot=args.no_snapshot,
            )
            if args.json_output:
                print(json.dumps(result, sort_keys=True))
            else:
                print(format_plan(
                    result,
                    applied=True,
                    snapshot_id=result["snapshot_id"],
                    archive_dir=result["archive_dir"],
                ))
        else:
            plan = plan_chop(
                root,
                baseline=args.baseline,
                snapshot_db=args.snapshot_db,
                cultivar_repo=chop_cultivar_repo,
                cultivar_ref=args.cultivar_ref,
                extra_keep=args.keep,
                remove_self=args.remove_self,
                archive_user_config=args.archive_user_config,
                user_home=args.user_home,
                no_snapshot=args.no_snapshot,
            )
            if args.json_output:
                print(json.dumps(plan, sort_keys=True))
            else:
                print(format_plan(plan))
    elif action == "install":
        if args.root is None:
            raise ValueError("pass --root <dir> for an isolated rehearsal, or use an approved SOURCE_PLAN for live installs")
        if args.stage is not None or args.digest is not None:
            if args.stage is None or not args.digest:
                raise ValueError("pass both --stage and --digest together")
            stage, digest = args.stage.resolve(strict=True), args.digest
        else:
            stage, digest, _ = selected_stage(args.work.resolve(), args.repos.resolve(),
                                              args.cultivar_repo, args.cultivar_ref, cultivar=args.cultivar)
        installer = Path(__file__).resolve().with_name("transaction.py")
        apply_stage(installer, stage, digest, root)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as exc:
        cmd_name = "tam chop" if (len(sys.argv) > 1 and sys.argv[1] == "chop") else "tam grow"
        raise SystemExit(f"{cmd_name}: {exc}")
