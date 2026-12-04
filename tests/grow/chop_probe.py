"""Observe Grow chop functions using a disposable fixture root."""
from contextlib import redirect_stdout
import hashlib
import json
from pathlib import Path
import sys

import chop
from transaction import Installation, inventory, write_json


def observe(action, data):
    if action == "plan":
        return chop.plan_chop(
            Path(data["root"]),
            baseline=Path(data["baseline"]) if data.get("baseline") else None,
            snapshot_db=Path(data["snapshot_db"]) if data.get("snapshot_db") else None,
            extra_keep=tuple(data.get("keep", ())),
            remove_self=bool(data.get("remove_self", False)),
            archive_user_config=bool(data.get("archive_user_config", False)),
            user_home=Path(data["user_home"]) if data.get("user_home") else None,
            no_snapshot=bool(data.get("no_snapshot", False)),
        )
    if action == "apply":
        return chop.apply_chop(
            Path(data["root"]),
            baseline=Path(data["baseline"]) if data.get("baseline") else None,
            snapshot_db=Path(data["snapshot_db"]) if data.get("snapshot_db") else None,
            extra_keep=tuple(data.get("keep", ())),
            remove_self=bool(data.get("remove_self", False)),
            archive_user_config=bool(data.get("archive_user_config", False)),
            user_home=Path(data["user_home"]) if data.get("user_home") else None,
            no_snapshot=bool(data.get("no_snapshot", False)),
        )
    if action == "activate":
        stage = Path(data["stage"])
        manifest = stage / "manifest.json"
        write_json(manifest, {
            "version": data.get("version", "0.7.15"),
            "components": {},
            "files": inventory(stage / "payload"),
        })
        digest = hashlib.sha256(manifest.read_bytes()).hexdigest()
        install = Installation(Path(data["root"]))
        with install.locked():
            install.retain(stage, digest)
            install.start(None, digest)
        return {"digest": digest}
    raise ValueError(f"unknown chop operation: {action}")


if __name__ == "__main__":
    try:
        with redirect_stdout(sys.stderr):
            result = observe(sys.argv[1], json.load(sys.stdin))
    except ValueError as error:
        result = {"error": str(error)}
    print(json.dumps(result))
