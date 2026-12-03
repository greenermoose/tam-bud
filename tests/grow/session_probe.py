"""Return observations from Python-only Grow session entry points."""
from contextlib import redirect_stdout
import json
import os
from pathlib import Path
import subprocess
import sys
from unittest.mock import patch

import build
import session_settings
from transaction import Installation, PAYLOAD_CURRENT


def observe(action, spec):
    if action == "constants":
        return {"components": build.COMPONENTS, "payload": PAYLOAD_CURRENT,
                "required": session_settings.REQUIRED, "portals": session_settings.PORTALS,
                "stock": session_settings.STOCK_WLR.decode()}
    if action == "paths":
        root = Installation(Path(spec["root"]))
        return {name: str(getattr(root, name)) for name in ("active", "pending", "runtime")}
    if action == "revisions":
        base = Path(spec["base"])
        return build.revisions(base, base / "tamlinux", spec["version"])
    if action == "cli":
        with patch.object(session_settings.SessionSettings, "ready") as ready, \
                patch.object(session_settings.SessionSettings, "__init__", return_value=None):
            session_settings.run_cli(spec["flags"])
            return {"session": ready.call_args.kwargs["session"]}
    if action == "ready":
        failure = subprocess.CalledProcessError(1, "reload") if spec.get("interrupt") else None
        with patch.dict(os.environ, spec["env"], clear=True), \
                patch.object(session_settings, "reload_units", side_effect=failure) as reload_units:
            settings = session_settings.SessionSettings()
            for _ in range(spec.get("repeat", 1)):
                settings.ready(Path(spec["defaults"]), Path(spec["active"]), Path(spec["pending"]),
                               session=spec.get("session"))
            return {"reloads": reload_units.call_count}
    raise ValueError(f"unknown session test operation: {action}")


if __name__ == "__main__":
    with redirect_stdout(sys.stderr):
        try:
            result = observe(sys.argv[1], json.load(sys.stdin))
        except (ValueError, subprocess.CalledProcessError) as error:
            result = {"error": str(error), "type": type(error).__name__}
    print(json.dumps(result))
