"""Prepare a Grow installation in a test root or report verify_root results."""
from contextlib import redirect_stdout
import hashlib
import json
from pathlib import Path
import sys

from transaction import Installation, PAYLOAD_CURRENT, inventory, write_json
from verify import verify_root


def main(command, root, *args):
    root = Path(root)
    if command == "payload":
        return {"path": PAYLOAD_CURRENT}
    if command == "activate":
        stage = Path(args[0])
        manifest = stage / "manifest.json"
        write_json(manifest, {"version": "0.6.32", "files": inventory(stage / "payload")})
        digest = hashlib.sha256(manifest.read_bytes()).hexdigest()
        install = Installation(root)
        with install.locked():
            install.retain(stage, digest)
            install.start(None, digest)
        return {}
    if command == "verify":
        return verify_root(root, check_runtime=False)
    raise ValueError(f"unknown verify operation: {command}")


if __name__ == "__main__":
    with redirect_stdout(sys.stderr):
        result = main(*sys.argv[1:])
    print(json.dumps(result))
