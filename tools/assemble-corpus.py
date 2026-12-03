#!/usr/bin/env python3
"""Materialize the essential or complete Guide and regenerate its indexes."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import sys
from tempfile import TemporaryDirectory

import corpus_pipeline as pipeline

ROOT = Path(__file__).resolve().parents[1]
LINK = re.compile(r'(<a\b[^>]*?)\s+href\s*=\s*(["\'])(.*?)\2', re.I | re.S)
PATHS = re.compile(r'(<meta\s+name="paths"\s+content=")([^"]*)("\s*/?>)')


def project_page(text, paths, path_ids):
    def link(match):
        address = match[3]
        target = address.split("?", 1)[0].split("#", 1)[0]
        if target.endswith(".html") and ":" not in target and target not in paths:
            return match[1]
        return match[0]

    def memberships(match):
        retained = [item.strip() for item in match[2].split(",")
                    if item.strip().split(":", 1)[0] in path_ids]
        return match[1] + ", ".join(retained) + match[3] if retained else ""

    return PATHS.sub(memberships, LINK.sub(link, text))


def materialize(tree, sources):
    knowledge = tree / "knowledge"
    knowledge.mkdir()
    revisions = {}
    files = {}
    for source in sources:
        content = source / "knowledge"
        seed = content / "revisions.json"
        if seed.is_file():
            revisions.update(json.loads(seed.read_text()))
        for path in sorted(content.rglob("*")):
            if not path.is_file():
                continue
            rel = path.relative_to(content).as_posix()
            if rel in pipeline.OUTPUTS or rel == "revisions.json":
                continue
            if rel in files:
                raise ValueError(f"duplicate corpus path: {rel}")
            files[rel] = path
    paths = set(files)
    path_ids = set()
    for rel, path in files.items():
        if rel.startswith("paths/") and rel.endswith(".html"):
            topic = re.search(r'<meta name="topic" content="([^"]+)"', path.read_text())
            if topic:
                path_ids.add(topic[1])
    for rel, path in files.items():
        target = knowledge / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        if len(sources) == 1 and rel.endswith(".html"):
            target.write_text(project_page(path.read_text(), paths, path_ids))
            shutil.copystat(path, target)
        else:
            shutil.copy2(path, target)
    (knowledge / "revisions.json").write_text(json.dumps(revisions, sort_keys=True))
    for name in ("src", "tools"):
        (tree / name).symlink_to(ROOT / name, target_is_directory=True)
    (tree / "tests").mkdir()
    guide_checks = "guide.sh" if len(sources) > 1 else "guide-essential.sh"
    (tree / "tests/guide.sh").symlink_to(ROOT / "tests" / guide_checks)
    identity = hashlib.sha256()
    for rel in sorted(files):
        identity.update(rel.encode() + b"\0" + (knowledge / rel).read_bytes())
    (knowledge / ".build_id").write_text(identity.hexdigest()[:12] + "\n")
    return knowledge


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--alot", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--reader")
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    sources = [ROOT]
    try:
        if args.alot:
            if not (args.alot / "knowledge").is_dir():
                raise ValueError(f"--alot has no knowledge/ directory: {args.alot}")
            sources.append(args.alot.resolve())
            pipeline.TLDR_BUILDER = sources[1] / "tools/build-tldr-index.py"
        with TemporaryDirectory(prefix="tam-corpus-") as work:
            tree = Path(work)
            knowledge = materialize(tree, sources)
            if pipeline.run(tree, "check" if args.check else "build", args.reader):
                return 1
            entries = json.loads((knowledge / "index.json").read_text())
            available = {p.relative_to(knowledge).as_posix() for p in knowledge.rglob("*")
                         if p.is_file()}
            builder = pipeline.load_module("build-index")
            for entry in entries:
                rel = entry["path"]
                document = builder.LearningHTML((knowledge / rel).read_text())
                broken = list(pipeline.broken_internal_links(
                    document.hrefs, available, entry["search"]["anchors"]))
                if broken:
                    raise ValueError(f"{rel}: unresolved links: {', '.join(broken)}")
            if args.output:
                if args.output.exists():
                    shutil.rmtree(args.output)
                shutil.copytree(knowledge, args.output,
                                ignore=shutil.ignore_patterns("revisions.json"))
    except (OSError, ValueError, KeyError) as error:
        print(f"tam corpus: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
