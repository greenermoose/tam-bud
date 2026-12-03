"""Expose the results of individual Grow build-cache operations."""
import json
from pathlib import Path
import sys

import build


def main():
    command, *args = sys.argv[1:]
    if command == "cache":
        root, name, key, payload = args
        calls = []

        def builder(tmp_dir, _target):
            calls.append(payload)
            out = tmp_dir / "dest"
            subject = out / "usr/bin/demo"
            subject.parent.mkdir(parents=True)
            subject.write_text(payload)
            subject.chmod(0o755)
            return out

        path, hit = build.ensure_cached(Path(root), name, key, builder)
        return {"path": str(path), "hit": hit, "calls": calls}
    if command == "clone":
        source, target = map(Path, args)
        try:
            build.clone_tree(source, target)
        except ValueError as error:
            return {"error": str(error)}
        return {}
    raise ValueError(f"unknown build-cache operation: {command}")


if __name__ == "__main__":
    print(json.dumps(main()))
