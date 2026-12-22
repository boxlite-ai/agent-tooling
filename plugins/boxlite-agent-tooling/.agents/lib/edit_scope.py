"""Resolve edit targets to managed worktrees and their shared installation revisions."""

import os
from pathlib import Path
import re
import stat
import subprocess
import sys


def entry(path):
    try:
        return path.lstat()
    except FileNotFoundError:
        return None


def resolve_target(path, links, *, intermediate=False, hops=0):
    """Keep each link's location while following the path to a possibly new file."""
    if hops > 40 or not path.is_absolute():
        raise ValueError("unresolved edit path")
    current = Path(path.anchor)
    for index, part in enumerate(path.parts[1:], 1):
        if part == "..":
            current = current.parent
            continue
        if part.lower() == ".git":
            raise ValueError("Git metadata is not a worktree edit")
        current /= part
        info = entry(current)
        directory = intermediate or index < len(path.parts) - 1
        if info is None:
            if intermediate:
                raise ValueError("dangling directory link")
            continue
        if stat.S_ISLNK(info.st_mode) or getattr(info, "st_reparse_tag", 0):
            links.append(current.parent)
            if ".." in path.parts[index + 1:]:
                raise ValueError("ambiguous parent after a link")
            link = current.parent / os.readlink(current)
            current = resolve_target(link, links, intermediate=directory, hops=hops + 1)
        elif directory != stat.S_ISDIR(info.st_mode):
            raise ValueError("expected directory ancestors and a file target")
    return current


def owner(directory):
    """A nearer Git file (linked worktree or submodule) wins over an outer clone."""
    for candidate in (directory, *directory.parents):
        if entry(candidate / ".git") is not None:
            return candidate
        head = entry(candidate / "HEAD")
        if head and stat.S_ISREG(head.st_mode) and all(
            (item := entry(candidate / name)) and stat.S_ISDIR(item.st_mode)
            for name in ("objects", "refs")
        ):
            raise ValueError("bare Git directory has no worktree")
    return None


def shared_revision(root, common):
    """Only confirmed absence of both markers exempts an independent checkout."""
    local = root / ".agent-tooling"
    cache = common / "agent-tooling"
    profile_dir, installation = entry(local), entry(cache)
    if profile_dir is None and installation is None:
        return None
    if profile_dir is not None:
        if not stat.S_ISDIR(profile_dir.st_mode):
            raise ValueError("invalid .agent-tooling directory")
        for name in ("profile.json", "hold"):
            info = entry(local / name)
            if info is not None and not stat.S_ISREG(info.st_mode):
                raise ValueError(f"invalid {name}")
    if installation is None or not stat.S_ISDIR(installation.st_mode):
        raise ValueError("missing shared installation")
    record = cache / "current"
    if not stat.S_ISREG(record.lstat().st_mode):
        raise ValueError("invalid installation record")
    with record.open("rb") as stream:
        revision = stream.read(42).removesuffix(b"\n")
    if not re.fullmatch(rb"[0-9a-f]{40}", revision):
        raise ValueError("invalid installation revision")
    checkout = cache / revision.decode("ascii")
    hooks = checkout / "plugins" / "boxlite-agent-tooling" / ".githooks"
    if not stat.S_ISDIR(checkout.lstat().st_mode) or not hooks.is_dir():
        raise ValueError("missing cached tooling checkout")
    # Inspect metadata only. A target repository cannot supply executable gate code.
    head = subprocess.check_output(
        ["git", "--git-dir", checkout / ".git", "rev-parse", "--verify", "HEAD^{commit}"],
        stdin=subprocess.DEVNULL,
    )
    if head.removesuffix(b"\n") != revision:
        raise ValueError("cached tooling revision mismatch")
    return revision


def worktrees(cwd, targets):
    roots = {}
    for target in targets:
        if not target or target.startswith("~") or "://" in target:
            raise ValueError("unsupported edit target")
        links = []
        destination = resolve_target(cwd / target, links)
        for directory in (*links, destination.parent):
            root = owner(directory)
            if root is not None:
                roots[root] = None
    for root in roots:
        top, common = subprocess.check_output(
            ["git", "-C", root, "rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir"],
            stdin=subprocess.DEVNULL,
        ).removesuffix(b"\n").split(b"\n")
        shared = Path(os.fsdecode(common))
        if b"\r" in top + common or not shared.is_absolute() or not root.samefile(os.fsdecode(top)):
            raise ValueError("unconfirmed worktree")
        try:
            revision = shared_revision(root, shared)
        except (OSError, ValueError, subprocess.CalledProcessError) as error:
            raise ValueError(f"repair agent-tooling in {root!s}: {error}") from error
        if revision is not None:
            yield revision + b" " + top


if __name__ == "__main__":
    try:
        base = Path(sys.argv[1])
        if not base.is_absolute():
            raise ValueError("expected absolute working directory")
        paths = (line.removesuffix("\n") for line in sys.stdin)
        for checkout in worktrees(base, paths):
            sys.stdout.buffer.write(checkout + b"\n")
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"edit scope: {error}")
