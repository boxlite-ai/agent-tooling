"""Public reads and local checks for research-backed questions. Checks never fetch."""
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import shutil
import sys


def proof(question, url):
    return hashlib.sha256((question + "\0" + url).encode()).hexdigest()


# curl inherits only these when set: the local proxy, a custom CA bundle and Windows system paths.
CURL_ENVIRONMENT = ("https_proxy", "HTTPS_PROXY", "all_proxy", "ALL_PROXY", "no_proxy", "NO_PROXY",
                    "CURL_CA_BUNDLE", "SSL_CERT_FILE", "SSL_CERT_DIR", "SystemRoot", "WINDIR")


def research_fetch(broker, url, curl):
    """Read one page through the local resolver and proxy.

    The agent's own curl reaches the same hosts, so the design broker's public-address
    pinning would guard nothing here.
    """
    broker["public_locator"](url)
    environment = {key: os.environ[key] for key in CURL_ENVIRONMENT if key in os.environ}
    try:
        output, errors = broker["bounded"]([
            curl, "--disable", "--silent", "--show-error", "--fail", "--proto", "=https",
            "--max-redirs", "0", "--connect-timeout", "3", "--max-time", "5",
            "--max-filesize", str(broker["LIMIT"]), "--write-out", "%{stderr}\n%{http_code}", url,
        ], timeout=6, env=environment)
    except broker["CommandFailed"] as failure:
        # Certificate failures add help text after the error line, so find the line by its prefix.
        lines = failure.errors.decode("utf-8", errors="replace").splitlines()
        cause = next((line for line in lines if line.startswith("curl: (")), None)
        raise ValueError(cause or f"curl exit {failure.code}") from None
    status = errors.decode("utf-8", errors="replace").rpartition("\n")[2]
    if status != "200":
        raise ValueError(f"HTTP {status}")
    return output.decode("utf-8", errors="replace")


def read_sources(arguments):
    # --ordinary before a pair opts that question into the silence deadline.
    pairs, ordinary = [], []
    while arguments:
        flagged = arguments[0] == "--ordinary"
        if flagged:
            arguments = arguments[1:]
        if len(arguments) < 2:
            raise ValueError("expected one to eight [--ordinary] QUESTION URL pairs")
        pairs.append((arguments[0], arguments[1]))
        ordinary.append(flagged)
        arguments = arguments[2:]
    if not 1 <= len(pairs) <= 8:
        raise ValueError("expected one to eight [--ordinary] QUESTION URL pairs")
    broker = runpy.run_path(str(Path(__file__).with_name("design-worker-broker.py")))
    curl = shutil.which("curl")
    if not curl:
        raise ValueError("curl is required")
    batch = []
    for (question, url), flagged in zip(pairs, ordinary):
        if (not question.strip() or len(question.splitlines()) != 1 or question != question.strip()
                or re.search("[?？]", question[:-1])):
            raise ValueError("use the exact one-line question")
        if not re.fullmatch(r"https://[A-Za-z0-9.-]+(?:/[^\s?#(){}\[\]\\]*)?", url):
            raise ValueError("use a direct public HTTPS page without parameters or fragments")
        body = research_fetch(broker, url, curl)
        if not body.strip() or "\0" in body:
            raise ValueError("empty or binary source")
        batch.append({"proof": proof(question, url), "url": url, "body": body, "ordinary": flagged})
    print(json.dumps(batch))


LABELS = ("Recommendation", "Why", "Trade-off", "Source", "Question")
LINK = re.compile(r"\[([^\[\]]+)\]\((https://[^\s()]+)\)")
MARKER = re.compile(r"\(\s*recommended\s*\)", re.IGNORECASE)


def researched_question(text, reads):
    if not isinstance(text, str) or text.splitlines() != [text] or re.search("[?？]", text[:-1]):
        return None
    # The exact ask can itself contain a pipe, e.g. a shell pipeline.
    fields = [part.partition(" — ") for part in text.split(" | ", 4)]
    if tuple(label for label, _, _ in fields) != LABELS:
        return None
    values = [value.strip() for _, _, value in fields]
    if not all(re.search(r"\w", value) for value in values):
        return None
    recommendation, reason, cost, source, question = values
    if MARKER.search(text) or normalized(reason) == normalized(cost):
        return None
    link = LINK.fullmatch(source)
    if link and link[1].strip() and proof(question, link[2]) in reads:
        return recommendation, reason, question, proof(question, link[2])
    return None


def normalized(text):
    return " ".join(text.casefold().split()).rstrip(".")


def comparison(rows, recommendation, reason):
    if len(rows) != 3 or rows[0][0] != recommendation + " (Recommended)":
        return False
    names = set()
    for index, (label, pro, con) in enumerate(rows):
        name = normalized(label if index else recommendation)
        if name == "other" or re.search(r"\brecommended\b", name):
            return False
        if not all(re.search(r"\w", value) and len(value.splitlines()) == 1 for value in (label, pro, con)):
            return False
        if MARKER.search(pro) or MARKER.search(con) or normalized(pro) == normalized(con):
            return False
        names.add(name)
    return (len(names) == 3 and normalized(reason) not in names
            and normalized(reason) not in {normalized(value) for value in rows[0][1:]})


def native_choices(item, strings, recommendation, reason):
    options = item.get("options")
    if not isinstance(options, list) or len(options) != 3 or item.get("multiSelect", False) is not False:
        return False
    rows = []
    for option in options:
        if strings:
            label, _, description = option.partition(" | ")
        else:
            label, description = option["label"], option["description"]
        parts = re.fullmatch(r"Pro — ([^|]+) \| Con — ([^|]+)", description)
        if not parts:
            return False
        rows.append((label, *parts.groups()))
    return comparison(rows, recommendation, reason)


def table_choices(lines, recommendation, reason):
    # Display chunks can split the table. Only Stop sees the complete reply.
    end = len(lines)
    while end and not lines[end - 1].strip():
        end -= 1
    if end < 5:
        return False
    rows = []
    for line in lines[end - 5:end]:
        cells = line.strip().split("|")
        if len(cells) != 5 or cells[0] or cells[-1]:
            return False
        rows.append([cell.strip() for cell in cells[1:-1]])
    return (rows[0] == ["Option", "Pro", "Con"] and all(re.fullmatch(r":?-{3,}:?", c) for c in rows[1])
            and comparison(rows[2:], recommendation, reason))


def check(payload, reads, ordinary):
    """Return (0 pass | 2 research needed | 3 route cannot time out, ordinary entries)."""
    event = payload["hook_event_name"]
    review = json.loads(os.environ.get("QUESTION_REVIEW", "{}"))
    entries = []

    def flagged(parsed):
        # Fixed approvals keep their own fallback even if the agent flagged them.
        if parsed[3] in ordinary and parsed[2] not in os.environ.get("QUESTION_FIXED_ASKS", "").splitlines():
            entries.append({"question": parsed[2], "recommendation": parsed[0]})
            return True
        return False

    if event == "PreToolUse":
        tool = payload["tool_name"]
        field = "title" if tool == "request_user_input_async" else "question"
        host = {"AskUserQuestion": "claude", "request_user_input_async": "codex"}.get(tool)
        fixed = payload["tool_input"] == review.get(host)
        questions = payload["tool_input"]["questions"]
        if not isinstance(questions, list) or not questions:
            return 2, []
        parsed_items = []
        for item in questions:
            parsed = researched_question(item[field], reads)
            if not parsed or not (fixed or native_choices(item, field == "title", *parsed[:2])):
                return 2, []
            parsed_items.append(parsed)
        if fixed:
            return 0, []
        # A blocking question must end by the deadline: only launcher cards time out.
        if tool == "request_user_input":
            return 3, []
        marks = [flagged(parsed) for parsed in parsed_items]
        if tool == "AskUserQuestion" and (os.environ.get("QUESTION_CARD_TIMER") != "1" or not all(marks)):
            return 3, []
        return 0, entries

    text = payload["delta" if event == "MessageDisplay" else "last_assistant_message"]
    output = []
    for line in text.splitlines(keepends=True):
        plain = line.strip()
        if plain and not plain.startswith((">", "#", "`")) and re.search(r"[?？](?:\s|$|[*_])", plain):
            parsed = researched_question(plain, reads)
            if not parsed:
                if event == "Stop":
                    return 2, []
                line = "[Question withheld pending research.]" + line[len(line.rstrip("\r\n")):]
            elif event == "Stop":
                fixed = review and plain == review["codex"]["questions"][0]["title"]
                typed = parsed[2] in os.environ.get("QUESTION_FIXED_ASKS", "").splitlines()
                if not (fixed or typed or table_choices(output, *parsed[:2])):
                    return 2, []
                if not (fixed or typed):
                    flagged(parsed)
        output.append(line)
    replacement = "".join(output)
    if replacement != text:
        print(json.dumps({"hookSpecificOutput": {"hookEventName": event, "displayContent": replacement}}))
    return 0, entries if event == "Stop" else []


def current_reads(epoch):
    """Return (reads, ordinary) proofs from this prompt's receipt."""
    try:
        receipt = json.loads(os.environ.get("QUESTION_RECEIPT", "{}"))
    except (ValueError, RecursionError):
        return [], []
    if not isinstance(receipt, dict) or not epoch or receipt.get("epoch") != epoch:
        return [], []
    reads = receipt.get("reads")
    if (not isinstance(reads, list) or not 1 <= len(reads) <= 8
            or not all(isinstance(item, str) and re.fullmatch("[a-f0-9]{64}", item) for item in reads)):
        return [], []
    ordinary = receipt.get("ordinary", [])
    if not isinstance(ordinary, list) or not all(item in reads for item in ordinary):
        return [], []
    return reads, ordinary


if __name__ == "__main__":
    try:
        if sys.argv[1] == "read":
            read_sources(sys.argv[2:])
        else:
            status, entries = check(json.load(sys.stdin), *current_reads(sys.argv[2]))
            if status == 0 and entries and os.environ.get("QUESTION_ORDINARY_OUT"):
                Path(os.environ["QUESTION_ORDINARY_OUT"]).write_text(json.dumps(entries))
            if status:
                sys.exit(status)
    except (AttributeError, KeyError, TypeError, ValueError, OSError, RecursionError) as error:
        if sys.argv[1] == "read":
            print("question-research: public read failed:", error, file=sys.stderr)
        sys.exit(2)
