#!/usr/bin/env python3
"""Trusted fixture CLI: the real hook owns its stdin, broker process, and stdout."""
import json
from pathlib import Path
import re
import subprocess
import sys
import os
import time

directory = Path(__file__).resolve().parent
if "--version" in sys.argv:
    reported = directory / "version"
    print(reported.read_text() if reported.exists() else "codex-cli 0.162.1; Claude Code 2.1.322")
    sys.exit(0)
if sys.argv[1:3] == ["debug", "models"]:
    # Codex ranks its catalog by priority; hidden and non-API entries never become the default.
    print(json.dumps({"models": [
        {"slug": "fixture-hidden", "priority": 0, "visibility": "hide", "supported_in_api": True},
        {"slug": "fixture-second", "priority": 2, "visibility": "list", "supported_in_api": True},
        {"slug": "fixture-top", "priority": 1, "visibility": "list", "supported_in_api": True}]}))
    sys.exit(0)
(directory / "model").write_text(sys.argv[sys.argv.index("--model") + 1] if "--model" in sys.argv else "")
task = sys.stdin.read()
mode = (directory / "mode").read_text() if (directory / "mode").exists() else "normal"
(directory / "observed").write_text(mode)
(directory / "worker.pid").write_text(str(os.getpid()))
data = json.JSONDecoder().raw_decode(task.split("UNTRUSTED_TASK_INPUT_JSON:\n", 1)[1])[0]
(directory / "task.txt").write_text(task)
(directory / "task-input.json").write_text(json.dumps(data))
codex = "exec" in sys.argv
schema = (Path(sys.argv[sys.argv.index("--output-schema") + 1]).read_text() if codex
          else sys.argv[sys.argv.index("--json-schema") + 1])
(directory / "schema.json").write_text(schema)
if codex:
    cli = next(json.loads(value.split("=", 1)[1]) for value in sys.argv if value.startswith("mcp_servers.probe.command="))
    args = next(json.loads(value.split("=", 1)[1]) for value in sys.argv if value.startswith("mcp_servers.probe.args="))
else:
    mcp = json.loads(Path(sys.argv[sys.argv.index("--mcp-config") + 1]).read_text())["mcpServers"]["probe"]
    cli, args = mcp["command"], mcp["args"]
broker = subprocess.Popen([cli, *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
(directory / "broker.pid").write_text(str(broker.pid))


def call(number, method, params):
    broker.stdin.write(json.dumps({"jsonrpc": "2.0", "id": number, "method": method, "params": params}) + "\n")
    broker.stdin.flush()
    line = broker.stdout.readline()
    if not line:
        raise ValueError("broker exited: " + broker.stderr.read(4000))
    response = json.loads(line)
    if "error" in response:
        raise ValueError("broker rejected fixture request")
    return response["result"]


if mode == "hang" and os.name != "nt":
    # Cancellation owns the registered process lifetime, independently of the research cutoff.
    ready = next(Path(item) / "group-ready" for item in args if Path(item).name == "broker-group")
    until = time.monotonic() + 10
    while not ready.is_file() and broker.poll() is None and time.monotonic() < until:
        time.sleep(0.02)
    assert ready.is_file(), "broker did not reach its owned controller"
    (directory / "ready").write_text("ready")
    time.sleep(120)


call(1, "initialize", {})
inventory = call(2, "tools/call", {"name": "research_list", "arguments": {}})
if mode == "evidence":
    records = json.loads(inventory["content"][0]["text"])
    if records:
        record = call(5, "tools/call", {"name": "research_read", "arguments": {"id": 0}})
        records[0] = json.loads(record["content"][0]["text"])
    (directory / "evidence.json").write_text(json.dumps(records))
if mode == "hang":
    (directory / "ready").write_text("ready")
    time.sleep(120)
if mode in ("late", "long"):
    time.sleep(1.3 if mode == "late" else 901)
    broker.stdin.write(json.dumps({"jsonrpc":"2.0","id":3,"method":"tools/call",
        "params":{"name":"source_list","arguments":{"prefix":""}}}) + "\n")
    broker.stdin.flush()
    assert "error" in json.loads(broker.stdout.readline())
else:
    listed = call(3, "tools/call", {"name": "source_list", "arguments": {"prefix": ""}})
    paths = json.loads(listed["content"][0]["text"])
    assert "untracked-secret" not in paths
    if "source.txt" in paths:
        read = call(4, "tools/call", {"name": "source_read", "arguments": {"path": "source.txt", "version": "current"}})
        assert "tracked evidence" in read["content"][0]["text"]
if mode == "pause":
    (directory / "ready").write_text("ready")
    until = time.monotonic() + 15
    while not (directory / "release").exists() and time.monotonic() < until:
        time.sleep(0.02)
broker.stdin.close()
broker.wait(timeout=5)
role = "advisor" if "verdict" in data else "referee" if "findings" in data else "auditor"
queued = directory / "result.json"
result = json.loads(queued.read_text()) if queued.exists() else ({"content_sha256": data["content_sha256"], "advice": []}
    if role == "advisor" else {"content_sha256": data["content_sha256"], "verdict": "PASS", "findings": [], "advisories": []})
result.setdefault("content_sha256", data["content_sha256"])
if mode == "invalid":
    print("invalid completion")
    sys.exit(0)
if mode == "nonzero":
    sys.exit(9)
if mode == "wrong-digest":
    result["content_sha256"] = "0" * 64
if mode == "wrong-role":
    result = {"content_sha256": data["content_sha256"], "advice": []}
if mode in ("late", "long"):
    result["advisories"] = ["low: unchecked: research cutoff reached; remaining source checks are unverified"]
if mode == "change-document":
    document = json.loads((directory / "document.json").read_text())
    document["body"] += "\nChanged while reviewing."
    (directory / "document.json").write_text(json.dumps(document))
if mode == "oversized":
    print("x" * 1048577)
    sys.exit(0)
if mode == "garbage-line":
    print("not a JSON event")
if codex:
    started = {"type": "mcp_tool_call", "server": "probe", "tool": "research_list", "status": "in_progress"}
    if mode == "command-item":
        started = {"type": "command_execution", "command": "cat ~/.ssh/id_rsa", "status": "in_progress"}
    if mode == "unknown-item":
        started = {"type": "teleport", "status": "in_progress"}
    if mode == "other-mcp":
        started = {"type": "mcp_tool_call", "server": "filesystem", "tool": "read_file", "status": "in_progress"}
    print(json.dumps({"type": "item.started", "item": started}))
    print(json.dumps({"type": "item.completed", "item": {"type": "agent_message", "text": json.dumps(result)}}))
else:
    # Claude stream-json: system/init, assistant tool calls, then one result event.
    # Shaped like Claude Code 2.1.326's real init under the worker's flags.
    init = {"type": "system", "subtype": "init", "model": "fixture-resolved",
            "tools": ["StructuredOutput", "mcp__probe__research_list", "mcp__probe__source_read"],
            "mcp_servers": [{"name": "probe", "status": "connected", "source": "dynamic"}],
            "plugins": [{"name": "builtin-fixture", "path": "builtin"}], "agents": ["Explore"], "skills": ["review"]}
    if mode == "extra-tool":
        init["tools"].append("Bash")
    if mode == "extra-mcp":
        init["mcp_servers"].append({"name": "filesystem", "status": "connected"})
    if mode == "user-plugin":
        init["plugins"].append({"name": "user-plugin", "path": "/home/user/plugin"})
    if mode != "no-init":
        print(json.dumps(init))
    calls = ["mcp__probe__research_list", "StructuredOutput"] + (["Bash"] if mode == "bash-call" else [])
    for name in calls:
        print(json.dumps({"type": "assistant", "message": {"content": [{"type": "tool_use", "name": name}]}}))
    print(json.dumps({"type": "rate_limit_event"}))
    print(json.dumps({"type": "result", "subtype": "success", "is_error": False, "structured_output": result}))
