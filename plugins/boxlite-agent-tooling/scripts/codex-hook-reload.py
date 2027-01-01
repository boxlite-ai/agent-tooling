"""Ask the current user's Codex daemon to reload already approved hooks."""

import hashlib
import json
import os
from pathlib import Path
import re
import signal
import stat
import sys


NAME = "boxlite-agent-tooling"
PLUGIN = f"{NAME}@{NAME}"
HOOKS = "hooks/codex-hooks.json"
ROOT = Path(__file__).resolve().parents[1]


def require(condition):
    if not condition:
        raise ValueError("incomplete recovery evidence")


def control_socket(home):
    # Codex advertises a symlink into its private per-user socket directory.
    link = home / "app-server-control" / "app-server-control.sock"
    uid = os.geteuid()
    for folder in (home, link.parent):
        info = folder.lstat()
        require(stat.S_ISDIR(info.st_mode) and info.st_uid == uid and not info.st_mode & 0o022)
    directory = Path("/tmp").resolve() / f"codex-daemon-{uid}"
    info = directory.lstat()
    require(stat.S_ISDIR(info.st_mode) and info.st_uid == uid and stat.S_IMODE(info.st_mode) == 0o700)
    target = directory / hashlib.sha256(os.fsencode(link)).hexdigest()
    require(link.is_symlink() and os.readlink(link) == str(target))
    info = target.lstat()
    require(stat.S_ISSOCK(info.st_mode) and info.st_uid == uid and not info.st_mode & 0o077)
    return str(target)


def declarations(bundle):
    for name, groups in json.loads(bundle)["hooks"].items():
        event = re.sub(r"(?<!^)([A-Z])", r"_\1", name).lower()
        for group, match in enumerate(groups):
            for index, _ in enumerate(match["hooks"]):
                yield f"{PLUGIN}:{HOOKS}:{event}:{group}:{index}"


def check_inventory(result, home, source, bundle, approvals):
    entry, = result["data"]
    require(entry["cwd"] == str(home) and entry["errors"] == [] and entry["warnings"] == [])
    remaining = set(declarations(bundle))
    enabled = False
    for hook in entry["hooks"]:
        key = hook["key"]
        if hook["pluginId"] != PLUGIN and not key.startswith(PLUGIN + ":"):
            continue
        require(hook["pluginId"] == PLUGIN and hook["source"] == "plugin")
        require(hook["sourcePath"] == str(source) and key in remaining)
        remaining.remove(key)
        if hook["enabled"] is False:
            continue
        require(hook["enabled"] is True and hook["trustStatus"] == "trusted")
        saved = approvals[key]
        current = hook["currentHash"]
        require(re.fullmatch(r"sha256:[0-9a-f]{64}/sha256:[0-9a-f]{64}", current))
        require(current == saved["trusted_hash"] + "/" + saved["trusted_content_hash"])
        enabled = True
    require(enabled and not remaining)


def request(ws, seq, method, params):
    ws.send(json.dumps({"id": seq, "method": method, "params": params}))
    for _ in range(32):
        reply = json.loads(ws.recv(timeout=2))
        if "id" not in reply and isinstance(reply.get("method"), str):
            continue  # Notifications may precede a response.
        require(type(reply["id"]) is int and reply["id"] == seq)
        require("error" not in reply and "method" not in reply)
        return reply["result"]
    raise ValueError("too many notifications")


def reload_hooks(home, connect, toml):
    manifest = json.loads((ROOT / ".codex-plugin/plugin.json").read_bytes())
    version = manifest["version"]
    require(manifest["name"] == NAME and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version))
    source = home / "plugins/cache" / NAME / NAME / version / HOOKS
    bundle = (ROOT / HOOKS).read_bytes()
    require(source.read_bytes() == bundle)
    config = home / "config.toml"
    raw = config.read_bytes()
    approvals = toml.loads(raw.decode("utf-8"))["hooks"]["state"]
    with connect(control_socket(home), open_timeout=2, close_timeout=0.5) as ws:
        request(ws, 1, "initialize", {
            "clientInfo": {"name": "boxlite-hook-reload", "version": version},
            "capabilities": {"experimentalApi": True},
        })
        ws.send(json.dumps({"method": "initialized", "params": {}}))
        inventory = request(ws, 2, "hooks/list", {"cwds": [str(home)]})
        check_inventory(inventory, home, source, bundle, approvals)
        require(config.read_bytes() == raw and source.read_bytes() == bundle)
        result = request(ws, 3, "config/batchWrite", {"edits": [], "reloadUserConfig": True})
        require(result["status"] == "ok")


def deadline_expired(_signum, _frame):
    raise TimeoutError


def main():
    if not sys.flags.isolated or os.name != "posix" or len(sys.argv) != 1:
        sys.exit("Run python3 -I -B codex-hook-reload.py on the local Unix host.")
    try:
        import tomllib
        from websockets.sync.client import unix_connect
    except ImportError:
        sys.exit("Use Python 3.11+ with websockets.sync installed in the selected environment.")
    signal.signal(signal.SIGALRM, deadline_expired)
    signal.alarm(8)
    try:
        home = Path(os.environ.get("CODEX_HOME", Path.home() / ".codex"))
        require(home.is_absolute())
        reload_hooks(home.resolve(strict=True), unix_connect, tomllib)
    except Exception:
        # Config parse errors and server replies can contain private settings.
        sys.exit("Reload not confirmed. Check the local daemon and review BoxLite hooks in /hooks.")
    finally:
        signal.alarm(0)
    print("Codex accepted the runtime reload. Verify hook execution on your next command.")


if __name__ == "__main__":
    main()
