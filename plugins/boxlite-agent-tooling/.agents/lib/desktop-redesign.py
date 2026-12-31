"""Read original Desktop deliveries for one stopped design on a trusted local account."""

import json
import os
import re
import stat
import sys
import time
from pathlib import Path

START = "<send_user_message_question_reply>"
END = "</send_user_message_question_reply>"


def require(condition):
    if not condition:
        raise ValueError("unverified Desktop delivery")


def owned(path, kind):
    info = path.lstat()
    require(kind(info.st_mode) and info.st_uid == os.getuid() and not info.st_mode & 0o022)
    return info


def session_path(session):
    import pwd

    home = Path(pwd.getpwuid(os.getuid()).pw_dir)
    owned(home, stat.S_ISDIR)
    store = home / ".codex"
    require(os.environ.get("CODEX_HOME", str(store)) == str(store))
    owned(store, stat.S_ISDIR)
    directories = [store / "sessions"]
    budget = 50000
    for pattern in (r"\d{4}", r"\d\d", r"\d\d", rf"rollout-.*-{session}\.jsonl"):
        matches = []
        for directory in directories:
            owned(directory, stat.S_ISDIR)
            with os.scandir(directory) as entries:
                for entry in entries:
                    budget -= 1
                    require(budget >= 0)
                    if re.fullmatch(pattern, entry.name):
                        matches.append(Path(entry.path))
        directories = matches
    path, = directories
    return path


def events(path):
    info = owned(path, stat.S_ISREG)
    require(info.st_nlink == 1 and info.st_size <= 256 * 1024 * 1024)

    def unchanged(current):
        require(os.path.samestat(info, current) and info.st_size == current.st_size
                and info.st_ctime_ns == current.st_ctime_ns and info.st_mtime_ns == current.st_mtime_ns)

    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as stream:
        unchanged(os.fstat(stream.fileno()))
        remaining = info.st_size
        while remaining:
            line = stream.readline(min(remaining, 4 * 1024 * 1024))
            require(line.endswith(b"\n"))
            remaining -= len(line)
            event = json.loads(line)
            yield event["type"], event["payload"]
        unchanged(os.fstat(stream.fileno()))
        unchanged(path.lstat())


def selection(text, questions, item, received):
    # A native answer is a separate user event with no composer client ID.
    require("client_id" not in item and text.endswith(END))
    reply, = json.loads(text[len(START):-len(END)])
    require(set(reply) == {"question", "questionItemId", "answer"})
    tool, call, index = json.loads(reply["questionItemId"])
    require(tool == "request_user_input_async" and type(index) is int and index == 0)
    presented, options = questions.pop(call)
    require(presented <= received)
    question, = options
    require(question["title"] and question["title"] == reply["question"] and isinstance(question["options"], list))
    require(question["options"].count(reply["answer"]) == 1)
    return reply["answer"]


def delivery(records, message, session, turn, issued):
    text, = message["content"]
    value = text["text"]
    require(text == {"type": "input_text", "text": value} and len(value.encode()) <= 65536)
    meta = message["internal_chat_message_metadata_passthrough"]
    require(meta["content_item_kinds"] == ["user.text"] and meta["turn_id"] == turn)
    require(meta["content_item_metadata"] == [{"provenance": {"type": "user"}}])
    require(issued <= meta["create_time"] <= time.time())
    kind, completed = next(records)
    require(kind == "event_msg" and completed["type"] == "item_completed")
    require(completed["thread_id"] == session and completed["turn_id"] == turn)
    # Desktop timestamps the completion separately from creating the message.
    require(0 <= completed["completed_at_ms"] - int(meta["create_time"] * 1000) <= 1000)
    item = completed["item"]
    require(item["type"] == "UserMessage" and item["id"])
    require(item["content"] == [{"type": "text", "text": value, "text_elements": []}])
    return value.strip(), item, completed["completed_at_ms"]


def resolve(request):
    session = os.environ["CODEX_THREAD_ID"]
    binding = request["spec"]["binding"]
    require(re.fullmatch(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", session))
    require(session == binding["session"] and request["status"] in ("pending", "expired"))
    require(request["spec"]["prefix"] == "design-decision:" and re.fullmatch("[0-9a-f]{32}", request["id"]))
    prefix = "design-decision: " + request["id"] + " "
    records = events(session_path(session))
    kind, header = next(records)
    require(kind == "session_meta" and header["originator"] == "Codex Desktop" and header["source"] == "vscode")
    require(header["thread_source"] == "user" and header["account_scoped"] is True)
    require(header["id"] == header["session_id"] == session and header["cwd"] == binding["root"])
    require(not header.get("forked_from_id"))
    answers = {}
    turn = None
    ready = first = interactive = False
    questions = {}
    for kind, payload in records:
        require(kind != "session_meta")
        if kind == "event_msg" and payload["type"] == "task_started":
            origin = payload.get("turn_attribution") or {}
            turn = payload["turn_id"]
            ready = False
            first = True
            questions.clear()
            interactive = (turn and origin.get("turn_trigger") in ("composer", "remote_ios")
                           and origin.get("turn_id") == origin.get("root_turn_id") == payload.get("root_turn_id") == turn
                           and origin.get("parent_turn_id") is None and origin.get("initiating_agent_path") is None)
        elif kind == "event_msg" and payload["type"] in ("task_complete", "turn_aborted"):
            turn = None
            ready = False
            questions.clear()
        elif kind == "turn_context" and turn:
            ready = (interactive and payload.get("cwd") == binding["root"]
                     and payload.get("turn_id") == payload.get("root_turn_id") == turn)
        elif kind == "event_msg" and payload["type"] == "item_completed":
            item = payload["item"]
            if item["type"] == "AgentMessage" and item.get("delivery") == "async" and item.get("questions") and ready:
                require(payload["thread_id"] == session and payload["turn_id"] == turn)
                require(item["id"] and item["id"] not in questions)
                if payload["completed_at_ms"] >= request["created_at"] * 1000:
                    questions[item["id"]] = (payload["completed_at_ms"], item["questions"])
            if item["type"] == "UserMessage":
                require(not any(prefix in part.get("text", "") for part in item["content"]))
        elif kind == "event_msg" and payload["type"] == "thread_rolled_back":
            raise ValueError("rolled back")
        elif kind == "response_item" and payload.get("role") == "user":
            initial, first = first, False
            if not any(prefix in part.get("text", "") for part in payload["content"]):
                continue
            require(ready and payload["type"] == "message")
            text, item, received = delivery(records, payload, session, turn, request["created_at"])
            if text.startswith(START):
                route, answer = "selection", selection(text, questions, item, received)
            else:
                require(initial and isinstance(item.get("client_id"), str) and item["client_id"])
                route, answer = "typed", text
            require(route not in answers and answer.startswith(prefix + "Redesign "))
            require(len(answer.splitlines()) == 1)
            answers[route] = answer
    answer, = set(answers.values())
    return {"prompt": answer}


if __name__ == "__main__":
    try:
        require(sys.platform == "darwin" and len(sys.argv) == 1)
        print(json.dumps(resolve(json.load(sys.stdin))))
    except (AttributeError, ImportError, KeyError, OSError, OverflowError, RecursionError,
            StopIteration, TypeError, ValueError):
        sys.exit(1)
