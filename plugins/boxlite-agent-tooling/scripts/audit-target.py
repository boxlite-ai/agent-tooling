#!/usr/bin/env python3
"""Resolve the PR destination and unique comparison ancestor for one branch."""
import json
import re
import subprocess
import sys
from urllib.parse import quote, urlencode

REPOSITORY = r"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+"
OID = r"[a-f0-9]{40}(?:[a-f0-9]{24})?"


def resolve(root, branch, candidate, remote=None, destination=None, receiving_url=None, mode=None):
    def run(*args):
        return subprocess.run(args, cwd=root, stdin=subprocess.DEVNULL, capture_output=True,
                              check=True, timeout=15).stdout.decode().strip()

    def setting(key):
        try:
            return run("git", "config", "--get", "branch." + branch + "." + key)
        except subprocess.CalledProcessError as error:
            if error.returncode != 1:
                raise
            return ""

    def api(path, projection):
        return json.loads(run("gh", "api", "--hostname", host, path, "--jq", projection))

    def branch_tip(repository, ref):
        obj = api("repos/" + repository + "/git/ref/heads/" + quote(ref, safe=""), "{object:.object}")["object"]
        if obj["type"] != "commit" or not re.fullmatch(OID, obj["sha"]):
            raise ValueError("target ref must name a commit")
        return obj["sha"]

    if remote is None:
        remote = setting("pushRemote") or subprocess.run(["git", "config", "--get", "remote.pushDefault"],
                  cwd=root, capture_output=True, text=True, check=False).stdout.strip() or setting("remote") or "origin"
        ref = run("git", "for-each-ref", "--format=%(push:remoteref)", "refs/heads/" + branch)
        if ref and not ref.startswith("refs/heads/"):
            raise ValueError("push tracking does not select a branch")
        destination = ref.removeprefix("refs/heads/") or branch
    destination = destination or branch
    for name in (branch, destination):
        run("git", "check-ref-format", "refs/heads/" + name)
    if not re.fullmatch(OID, candidate):
        raise ValueError("invalid candidate commit")
    url = run("git", "remote", "get-url", "--push", "--", remote)
    if receiving_url is not None and url != receiving_url:
        raise ValueError("push endpoint differs from the selected remote")
    match = re.fullmatch(r"(?:https://|ssh://git@|git@)([A-Za-z0-9][A-Za-z0-9.-]*)[/:](" + REPOSITORY + r")", url)
    if not match:
        raise ValueError("GitHub head repository unavailable")
    host, head_repo = match[1].lower(), match[2].removesuffix(".git")
    if mode == "published":
        if branch_tip(head_repo, destination) != candidate:
            raise ValueError("published head differs from the local candidate")
    declared_repo = setting("agent-tooling-target-repo")
    repo = declared_repo or head_repo
    if not re.fullmatch(REPOSITORY, repo) or repo.split("/")[1] in (".", ".."):
        raise ValueError("invalid target repository")
    declared_ref = setting("gh-merge-base")
    query = urlencode({"state": "open", "head": head_repo.split("/")[0] + ":" + destination, "per_page": 100})
    repositories = [repo]
    if not declared_repo:
        parent = api("repos/" + head_repo, "{parent:.parent.full_name}").get("parent")
        if parent:
            if not re.fullmatch(REPOSITORY, parent):
                raise ValueError("invalid fork parent")
            repositories.append(parent)
    matches = []
    for repository in repositories:
        pulls = api("repos/" + repository + "/pulls?" + query,
                    "map({head:{ref:.head.ref,repo:{full_name:.head.repo.full_name}},"
                    "base:{ref:.base.ref,repo:{full_name:.base.repo.full_name}}})")
        if not isinstance(pulls, list) or len(pulls) >= 100:
            raise ValueError("incomplete pull request lookup")
        matches.extend((repository, pr["base"]) for pr in pulls if pr["head"]["ref"] == destination
                       and (pr["head"]["repo"]["full_name"] or "").lower() == head_repo.lower())
    if len(matches) == 1:
        repo, base = matches[0]
        ref = base["ref"]
        if base["repo"]["full_name"].lower() != repo.lower() or (declared_ref and declared_ref != ref):
            raise ValueError("open PR conflicts with the declared destination")
    elif matches or not (declared_repo and declared_ref):
        raise ValueError("declare one target repository and branch")
    else:
        ref = declared_ref
    run("git", "check-ref-format", "refs/heads/" + ref)
    tip = branch_tip(repo, ref)
    try:
        run("git", "cat-file", "-e", tip + "^{commit}")
    except subprocess.CalledProcessError:
        run("git", "fetch", "--no-tags", "--no-write-fetch-head", "https://" + host + "/" + repo + ".git", tip)
    ancestors = run("git", "--no-replace-objects", "merge-base", "--all", tip, candidate).splitlines()
    if len(ancestors) != 1 or not re.fullmatch(OID, ancestors[0]):
        raise ValueError("a unique comparison ancestor is required")
    return {"host": host, "repo": repo.lower(), "ref": ref, "tip": tip, "ancestor": ancestors[0], "candidate": candidate,
            "head_repo": head_repo.lower(), "head_ref": destination}


if __name__ == "__main__":
    try:
        print(json.dumps(resolve(*sys.argv[1:]), sort_keys=True))
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
        sys.exit("audit-target: cannot verify the PR destination and unique comparison ancestor")
