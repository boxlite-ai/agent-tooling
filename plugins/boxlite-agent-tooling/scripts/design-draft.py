#!/usr/bin/env python3
"""Read a bounded UTF-8 design at its worktree-owned location."""
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess
import sys

LIMIT = 128000


def draft_file(root, branch, create):
    identity = hashlib.sha256(os.fsencode(root) + b"\0" + branch.encode()).hexdigest()
    directory = root
    for name in (".agents", "state", "design-drafts"):
        directory /= name
        if create:
            directory.mkdir(mode=0o700, exist_ok=True)
        if directory.resolve(strict=True) != directory or not directory.is_dir():
            raise ValueError("draft directory must be a worktree-local directory")
    path = directory / (identity + ".md")
    tracked = subprocess.run(["git", "ls-files", "-z", "--", path.relative_to(root)],
                             cwd=root, check=True, capture_output=True).stdout
    if tracked:
        raise ValueError("draft must be untracked")
    return path, "draft:" + identity


def access(action, root, branch, expected=None):
    path, identity = draft_file(root, branch, action == "create")
    if expected is not None and expected != identity:
        raise ValueError("draft belongs to another worktree or branch")
    if action == "create":
        body = sys.stdin.buffer.read(LIMIT + 1)
        if len(body) > LIMIT or not body.decode("utf-8").strip() or b"\0" in body:
            raise ValueError("expected a nonempty bounded UTF-8 draft on stdin")
        try:
            with open(path, "xb") as stream:
                stream.write(body)
        except FileExistsError:
            # Re-registration is idempotent and never overwrites a revision.
            if access("read", root, branch)["body"].encode() != body:
                raise ValueError("edit the existing draft at " + str(path)) from None
    before = path.lstat()
    if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or path.resolve(strict=True) != path:
        raise ValueError("draft must be a single-link regular file")
    if action == "path":
        return {"id": identity, "path": str(path)}
    fd = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
                 | getattr(os, "O_BINARY", 0))
    with os.fdopen(fd, "rb") as stream:
        opened = os.fstat(stream.fileno())
        if not os.path.samestat(before, opened):
            raise ValueError("draft changed before snapshot")
        body = stream.read(LIMIT + 1)
        after = path.lstat()
        if (not os.path.samestat(opened, after) or opened.st_mtime_ns != after.st_mtime_ns
                or opened.st_size != after.st_size or after.st_nlink != 1 or path.resolve() != path):
            raise ValueError("draft changed during snapshot")
    if len(body) > LIMIT or b"\0" in body:
        raise ValueError("invalid draft content")
    return {"id": identity, "path": str(path), "body": body.decode("utf-8")}


if __name__ == "__main__":
    try:
        action, root, branch, *binding = sys.argv[1:]
        print(json.dumps(access(action, Path(root), branch, *binding)))
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        sys.exit("design-draft: " + str(error))
