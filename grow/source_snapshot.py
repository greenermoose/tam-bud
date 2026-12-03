"""Extract a pinned local Git tree into a new source directory."""
import subprocess
import tarfile
import tempfile


def snapshot(repo, revision, target, env):
    target.mkdir(parents=True)
    with tempfile.TemporaryFile() as archive:
        subprocess.run(["/usr/bin/git", "-C", repo, "archive", revision],
                       stdout=archive, env=env, check=True)
        archive.seek(0)
        with tarfile.open(fileobj=archive) as tree:
            tree.extractall(target, filter="data")
