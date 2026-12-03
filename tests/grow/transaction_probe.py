"""Invoke one Grow transaction operation in an isolated test root."""
from contextlib import nullcontext, redirect_stdout
import hashlib
import json
import os
from pathlib import Path
import sys
from unittest.mock import patch

import transaction
from transaction import Installation, inventory, write_json


def invoke(root, spec):
    command = spec["op"]
    if command == "constants":
        return {"payload": transaction.PAYLOAD_CURRENT, "links": transaction.CULTIVAR_LINKS,
                "shell": transaction.PACKAGED_SHELL}
    system = Installation(root)
    if command == "paths":
        return {name: str(getattr(system, name)) for name in ("pending", "runtime", "active", "versions")}
    if "umask" in spec:
        os.umask(spec["umask"])
    with system.locked():
        if command == "retain":
            stage = Path(spec["stage"])
            manifest = stage / "manifest.json"
            write_json(manifest, {"version": spec["version"], "files": inventory(stage / "payload")})
            digest = hashlib.sha256(manifest.read_bytes()).hexdigest()
            system.retain(stage, digest)
            return {"digest": digest}
        if command == "start":
            effect = spec.get("copy_failure")
            injection = patch.object(transaction, "copy_file", side_effect=OSError(effect)) if effect else nullcontext()
            with injection:
                system.start(spec.get("old"), spec["new"])
            return {}
        if command == "complete":
            system.complete(reverse=spec.get("reverse", False))
            return {}
        if command == "current":
            return system.current()
        if command == "uninstall":
            system.uninstall()
            return {}
        if command == "lock":
            with system.locked():
                return {"entered": True}
    raise ValueError(f"unknown transaction operation: {command}")


if __name__ == "__main__":
    with redirect_stdout(sys.stderr):
        try:
            result = invoke(Path(sys.argv[1]), json.load(sys.stdin))
        except (ValueError, OSError) as error:
            result = {"error": str(error), "type": type(error).__name__}
    print(json.dumps(result))
