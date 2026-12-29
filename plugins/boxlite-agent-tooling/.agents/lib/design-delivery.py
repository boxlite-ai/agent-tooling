"""Match an interrupted TUI submission to one original, completed user delivery."""

import json
import os
import re
import stat
import sys
import time
from pathlib import Path

MAX_RECORD = 4 * 1024 * 1024
MAX_FILE = 256 * 1024 * 1024


def require(condition):
    if not condition:
        raise ValueError("unverified delivery")


def owner_only(metadata):
    require(metadata.st_uid == os.getuid() and not metadata.st_mode & 0o022)


def trusted_dir(path):
    metadata = path.lstat()
    owner_only(metadata)
    require(stat.S_ISDIR(metadata.st_mode))
    return path


def find_rollout(home, session):
    # Never follow a caller-selected transcript path or descend into other stores.
    directories = [trusted_dir(home / "sessions")]
    budget = 50000
    for pattern in (r"[0-9]{4}", r"[0-9]{2}", r"[0-9]{2}", rf"rollout-.*-{session}\.jsonl"):
        matches = []
        for directory in directories:
            with os.scandir(trusted_dir(directory)) as entries:
                for entry in entries:
                    budget -= 1
                    require(budget >= 0)
                    if re.fullmatch(pattern, entry.name):
                        matches.append(Path(entry.path))
        directories = matches
    require(len(directories) == 1)
    return directories[0]


def fingerprint(metadata):
    return (metadata.st_dev, metadata.st_ino, metadata.st_size, metadata.st_ctime_ns,
            metadata.st_mtime_ns, metadata.st_nlink, metadata.st_mode)


def records(path, private=False):
    # Nonblocking open keeps a substituted pipe from stalling the design transaction.
    before = path.lstat()
    owner_only(before)
    require(stat.S_ISREG(before.st_mode) and before.st_nlink == 1)
    require(not private or not before.st_mode & 0o077)
    require(before.st_size <= MAX_FILE)
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    with os.fdopen(os.open(path, flags), "rb") as stream:
        original = fingerprint(before)
        require(fingerprint(os.fstat(stream.fileno())) == original)
        remaining = before.st_size
        while remaining:
            line = stream.readline(min(MAX_RECORD, remaining))
            require(line.endswith(b"\n"))
            remaining -= len(line)
            yield line
        require(fingerprint(os.fstat(stream.fileno())) == original)
        require(fingerprint(path.lstat()) == original)


def submission(home, session, prefix, issued):
    found = None
    for line in records(home / "history.jsonl", private=True):
        if session.encode() not in line:
            continue
        item = json.loads(line)
        if item.get("session_id") != session:
            continue
        text = item["text"]
        if not text.lstrip().startswith(prefix):
            continue
        require(found is None and issued <= item["ts"] <= time.time())
        require(len(text.encode()) <= 1048576)
        found = (text, item["ts"])
    require(found is not None)
    return found


def original_message(payload, text, submitted):
    require(payload["type"] == "message" and payload["role"] == "user")
    require(payload["content"] == [{"type": "input_text", "text": text}])
    meta = payload["internal_chat_message_metadata_passthrough"]
    require(meta["content_item_kinds"] == ["user.text"])
    require(meta["content_item_metadata"] == [{"provenance": {"type": "user"}}])
    require(meta["turn_id"] and submitted <= meta["create_time"] <= time.time())
    return meta


def check_completion(event, meta, session, text):
    payload = event["payload"]
    require(event["type"] == "event_msg" and payload["type"] == "item_completed")
    require(payload["thread_id"] == session and payload["turn_id"] == meta["turn_id"])
    require(payload["completed_at_ms"] == int(meta["create_time"] * 1000))
    item = payload["item"]
    require(item["type"] == "UserMessage" and item["id"] and item["client_id"])
    require(item["content"] == [{"type": "text", "text": text, "text_elements": []}])


def original_checkout(path, session, text, submitted, prefix):
    lines = records(path)
    header = json.loads(next(lines))
    root = header["payload"]
    require(header["type"] == "session_meta" and root["originator"] == "codex-tui")
    require(root["id"] == root["session_id"] == session and root["thread_source"] == "user")
    require(root["account_scoped"] is True and os.path.isabs(root["cwd"]))
    delivered = False
    for line in lines:
        event = json.loads(line)
        kind, payload = event["type"], event["payload"]
        require(kind != "session_meta")
        if kind == "event_msg":
            # A rollback may invalidate a previously observed delivery.
            require(not delivered or payload["type"] != "thread_rolled_back")
            if payload["type"] == "item_completed" and payload["item"]["type"] == "UserMessage":
                for part in payload["item"]["content"]:
                    require(not part.get("text", "").lstrip().startswith(prefix))
        if kind != "response_item" or payload.get("role") != "user":
            continue
        if not any(part.get("text", "").lstrip().startswith(prefix) for part in payload["content"]):
            continue
        require(not delivered)
        meta = original_message(payload, text, submitted)
        check_completion(json.loads(next(lines)), meta, session, text)
        delivered = True
    require(delivered)
    return root["cwd"]


def recover(request):
    import pwd

    session = os.environ["CODEX_THREAD_ID"]
    require(re.fullmatch(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", session))
    require(request["spec"]["binding"]["session"] == session)
    require(request["spec"]["prefix"] == "design-decision:")
    require(request["status"] in ("pending", "expired"))
    require(re.fullmatch("[0-9a-f]{32}", request["id"]))
    home = trusted_dir(trusted_dir(Path(pwd.getpwuid(os.getuid()).pw_dir)) / ".codex")
    require(os.environ.get("CODEX_HOME", str(home)) == str(home))
    prefix = request["spec"]["prefix"] + " " + request["id"]
    text, submitted = submission(home, session, prefix, request["created_at"])
    path = find_rollout(home, session)
    checkout = original_checkout(path, session, text, submitted, prefix)
    return {"checkout": checkout, "prompt": text.strip().split("\n", 1)[0]}


if __name__ == "__main__":
    try:
        require(os.name == "posix" and len(sys.argv) == 1)
        print(json.dumps(recover(json.load(sys.stdin))))
    except (ImportError, KeyError, TypeError, ValueError, OSError, AttributeError,
            StopIteration, OverflowError, RecursionError):
        sys.exit("design-doc: original Codex delivery unavailable or ambiguous")
