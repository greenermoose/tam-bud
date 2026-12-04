"""Observe Grow preflight functions using a disposable fixture root."""
import hashlib
import json
from pathlib import Path
import sys

import build
import chop
import preflight
from transaction import PAYLOAD_CURRENT, clipboard_problems, inventory, write_json


def observe(action, data):
    if action == "providers":
        return {"commands": preflight.RUNTIME_COMMANDS, "files": preflight.RUNTIME_FILES,
                "build": list(preflight.BUILD_COMMANDS.values()),
                "headers": [pkg for _, _, pkg in preflight.BUILD_HEADERS],
                "declared": list(preflight.declared_packages()), "payload": PAYLOAD_CURRENT}
    if action == "runtime":
        return preflight.runtime_problems(Path(data["root"]), twig=data.get("twig", False))
    if action == "missing":
        return list(preflight.missing_pacman_packages(Path(data["root"]), twig=data.get("twig", False)))
    if action == "clipboard":
        return clipboard_problems(data["receipt"])
    if action == "owner":
        return preflight.ownership_problems(Path(data["root"]), data["paths"])
    if action == "seal":
        stage = Path(data["stage"])
        manifest = stage / "manifest.json"
        write_json(manifest, {**data["manifest"], "files": inventory(stage / "payload")})
        return {"digest": hashlib.sha256(manifest.read_bytes()).hexdigest()}
    if action == "build":
        return preflight.build_problems({"PATH": "/nonexistent"})
    if action == "notes":
        return {"text": build.render_version_notes(data["changelog"], data["version"])}
    if action == "cultivar_deps":
        return {"packages": preflight.cultivar_dependencies(
            data["repo"], data.get("ref", "HEAD"), data.get("rootstock", "arch-systemd"),
        )}
    if action == "cultivar_rootstock":
        return {"problems": preflight.cultivar_rootstock_problems(
            data["repo"], data.get("ref", "HEAD"), data.get("rootstock", "arch-systemd"),
        )}
    if action == "cultivar_seeds":
        return {"seeds": chop.cultivar_rootstock_seeds(
            data["repo"], data.get("ref", "HEAD"), data.get("rootstock", "arch-systemd"),
        )}
    raise ValueError(f"unknown preflight operation: {action}")


if __name__ == "__main__":
    try:
        result = observe(sys.argv[1], json.load(sys.stdin))
    except ValueError as error:
        result = {"error": str(error)}
    print(json.dumps(result))
