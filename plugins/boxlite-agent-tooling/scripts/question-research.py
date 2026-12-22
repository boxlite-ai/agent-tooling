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


LINK = re.compile(r"\[[^\[\]\r\n]+\]\((https://[^\s()]+)\)(?:。 *|\.? +)")


def has_rationale(text):
    start = re.match(r"(?:I recommend\b|We recommend\b|建议|推荐)", text, re.I)
    if not start:
        return False
    parts = re.split(r"\bbecause\b|因为", text[start.end():], maxsplit=1, flags=re.I)
    if len(parts) != 2:
        return False
    costs = re.split(r"\b(?:but|though|however)\b|但|代价是", parts[1], maxsplit=1, flags=re.I)
    return len(costs) == 2 and all(re.search(r"\w", part) for part in [parts[0], *costs])


def supported(text, reads):
    if not isinstance(text, str) or len(text.splitlines()) != 1:
        return False
    link = LINK.search(text)
    if not link:
        return False
    recommendation = text[:link.start()].strip()
    question = text[link.end():].strip()
    return bool(has_rationale(recommendation)
                and not re.search("[?？]", recommendation + question[:-1])
                and question and proof(question, link[1]) in reads)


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
