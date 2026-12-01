#!/usr/bin/env python3
"""Render target and candidate deltas from an isolated Git object reader."""
import importlib.util
import json
from pathlib import Path
import re
import shutil
import sys
import tempfile

spec = importlib.util.spec_from_file_location("broker", Path(__file__).with_name("design-worker-broker.py"))
broker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(broker)


def comparison(root, target, tree, directory):
    git = shutil.which("git")
    history = broker.isolated_history(root, directory, git)

    def isolated(*args):
        return broker.git(["--git-dir=" + str(history), *args], directory, git, 262144)

    candidate = target["candidate"]
    if not all(re.fullmatch(r"[0-9a-f]{40}(?:[0-9a-f]{24})?", obj)
               for obj in [target["ancestor"], target["tip"], candidate, tree]):
        raise ValueError("invalid tree or commit")
    if isolated("rev-parse", candidate + "^{tree}").decode().strip() != tree:
        candidate = isolated("-c", "user.name=Audit", "-c", "user.email=audit@localhost",
                             "commit-tree", tree, "-p", candidate, "-m", "Staged comparison").decode().strip()
    merged = isolated("merge-tree", "--write-tree", target["tip"], candidate).decode().strip()
    if not re.fullmatch(r"[0-9a-f]{40}(?:[0-9a-f]{24})?", merged):
        raise ValueError("integration tree unavailable")
    for title, old, new in (("Candidate from common ancestor", target["ancestor"], candidate),
                            ("Integrated candidate against target", target["tip"], merged)):
        print(title, flush=True)
        sys.stdout.buffer.write(isolated("diff", "--no-ext-diff", "--no-textconv", old, new))
        sys.stdout.buffer.flush()


if __name__ == "__main__":
    try:
        with tempfile.TemporaryDirectory() as scratch:
            comparison(Path(sys.argv[1]), json.loads(sys.argv[2]), sys.argv[3], Path(scratch))
    except (ValueError, KeyError, OSError):
        sys.exit("audit-target: incomplete integration evidence")
