"""Calls to Grow's cultivar resolver and command dispatcher."""
import json
from pathlib import Path
import sys
from unittest.mock import patch

import build
import main


def observe(action, path, *args):
    if action == "resolve":
        try:
            revision = build.resolve_cultivar_ref(Path(path), **({"cultivar": args[0]} if args else {}))
        except ValueError as error:
            return {"error": str(error)}
        return {"revision": revision}
    if action == "dispatch":
        with patch.object(main, "do_grow") as grow:
            main.main(["--cultivar", args[0], "--root", path])
        return {"calls": grow.call_count, "cultivar": grow.call_args.kwargs.get("cultivar") if grow.called else None}
    raise ValueError(f"unknown cultivar operation: {action}")


if __name__ == "__main__":
    print(json.dumps(observe(*sys.argv[1:])))
