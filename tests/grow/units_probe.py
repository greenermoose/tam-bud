"""Calls to Grow's component user-unit placement and its verify check."""
import json
from pathlib import Path
import sys

from layout import adopt_component_units
from transaction import PAYLOAD_CURRENT, inventory
from verify import unit_problems


def tree(root):
    return {path.relative_to(root).as_posix(): path.read_text()
            for path in sorted(root.rglob("*")) if path.is_file()}


def observe(action, root, *args):
    root = Path(root)
    if action == "payload":
        return {"path": PAYLOAD_CURRENT}
    if action == "adopt":
        try:
            adopted = adopt_component_units(root)
        except ValueError as error:
            return {"error": str(error)}
        return {"adopted": adopted, "files": tree(root)}
    if action == "verify":
        receipt = {"files": inventory(root)}
        return {"problems": unit_problems(root, receipt, check_foreign=args[0] == "foreign")}
    raise ValueError(f"unknown units operation: {action}")


if __name__ == "__main__":
    print(json.dumps(observe(*sys.argv[1:])))
