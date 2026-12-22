"""Public reads and local checks for research-backed questions. Checks never fetch."""
import hashlib
import json
import os
from pathlib import Path
import queue
import re
import runpy
import shutil
import sys


def proof(question, url):
    return hashlib.sha256((question + "\0" + url).encode()).hexdigest()


def read_sources(pairs):
    if not 2 <= len(pairs) <= 16 or len(pairs) % 2:
        raise ValueError("expected one to eight QUESTION URL pairs")
    fetch = runpy.run_path(str(Path(__file__).with_name("design-worker-broker.py")))["public_fetch"]
    curl = shutil.which("curl")
    if not curl:
        raise ValueError("curl is required")
    batch = []
    for question, url in zip(pairs[::2], pairs[1::2]):
        if (not question.strip() or len(question.splitlines()) != 1 or question != question.strip()
                or re.search("[?？]", question[:-1])):
            raise ValueError("use the exact one-line question")
        if not re.fullmatch(r"https://[A-Za-z0-9.-]+(?:/[^\s?#(){}\[\]\\]*)?", url):
            raise ValueError("use a direct public HTTPS page without parameters or fragments")
        body = fetch(url, curl)
        if not body.strip() or "\0" in body:
            raise ValueError("empty or binary source")
        batch.append({"proof": proof(question, url), "url": url, "body": body})
    print(json.dumps(batch))


LABELS = (
    ("Recommendation", "Why", "Trade-off", "Source", "Question"),
    ("建议", "理由", "取舍", "来源", "问题"),
)
LINK = re.compile(r"\[([^\[\]]+)\]\((https://[^\s()]+)\)")


def supported(text, reads):
    if not isinstance(text, str) or text.splitlines() != [text] or re.search("[?？]", text[:-1]):
        return False
    # The exact ask can itself contain a pipe, e.g. a shell pipeline.
    fields = [part.partition(" — ") for part in text.split(" | ", 4)]
    if tuple(label for label, _, _ in fields) not in LABELS:
        return False
    values = [value.strip() for _, _, value in fields]
    if not all(re.search(r"\w", value) for value in values):
        return False
    source, question = values[-2:]
    link = LINK.fullmatch(source)
    return bool(link and link[1].strip() and proof(question, link[2]) in reads)


def check(payload, reads):
    event = payload["hook_event_name"]
    if event == "PreToolUse":
        field = {"AskUserQuestion": "question", "request_user_input": "question",
                 "request_user_input_async": "title"}[payload["tool_name"]]
        questions = payload["tool_input"]["questions"]
        return (isinstance(questions, list) and bool(questions)
                and all(supported(item[field], reads) for item in questions))

    text = payload["delta" if event == "MessageDisplay" else "last_assistant_message"]
    output = []
    for line in text.splitlines(keepends=True):
        plain = line.strip()
        if (plain and not plain.startswith((">", "#", "`"))
                and re.search(r"[?？](?:\s|$|[*_])", plain)
                and not supported(plain, reads)):
            if event == "Stop":
                return False
            line = "[Question withheld pending research.]" + line[len(line.rstrip("\r\n")):]
        output.append(line)
    replacement = "".join(output)
    if replacement != text:
        print(json.dumps({"hookSpecificOutput": {"hookEventName": event, "displayContent": replacement}}))
    return True


def current_reads(epoch):
    try:
        receipt = json.loads(os.environ.get("QUESTION_RECEIPT", "{}"))
    except (ValueError, RecursionError):
        return []
    if not isinstance(receipt, dict) or not epoch or receipt.get("epoch") != epoch:
        return []
    reads = receipt.get("reads")
    if (not isinstance(reads, list) or not 1 <= len(reads) <= 8
            or not all(isinstance(item, str) and re.fullmatch("[a-f0-9]{64}", item) for item in reads)):
        return []
    return reads


if __name__ == "__main__":
    try:
        if sys.argv[1] == "read":
            read_sources(sys.argv[2:])
        else:
            if not check(json.load(sys.stdin), current_reads(sys.argv[2])):
                sys.exit(2)
    except (AttributeError, KeyError, TypeError, ValueError, OSError, queue.Empty, RecursionError) as error:
        if sys.argv[1] == "read":
            print("question-research: public read failed:", error, file=sys.stderr)
        sys.exit(2)
