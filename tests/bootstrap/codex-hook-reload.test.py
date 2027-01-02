"""Exercise the local Codex reload protocol without a user's client or config."""

import importlib.util
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import MagicMock, patch


SCRIPT = (Path(__file__).resolve().parents[2] / "plugins/boxlite-agent-tooling"
          / "scripts/codex-hook-reload.py")
spec = importlib.util.spec_from_file_location("hook_reload", SCRIPT)
helper = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helper)


class Recovery(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name).resolve()
        self.home = root / "home"
        release = root / "adopted"
        manifest = release / ".codex-plugin/plugin.json"
        manifest.parent.mkdir(parents=True)
        manifest.write_text(json.dumps({"name": helper.NAME, "version": "1.2.3"}))
        bundle = json.dumps({"hooks": {"PreToolUse": [{"hooks": [{}, {}]}]}})
        self.source = self.home / "plugins/cache" / helper.NAME / helper.NAME / "1.2.3" / helper.HOOKS
        for path in (release / helper.HOOKS, self.source):
            path.parent.mkdir(parents=True)
            path.write_text(bundle)
        self.config = self.home / "config.toml"
        self.config.write_text("original")
        self.approvals = {}
        self.hooks = []
        for index in range(2):
            key = f"{helper.PLUGIN}:{helper.HOOKS}:pre_tool_use:0:{index}"
            saved = {"trusted_hash": "sha256:" + "a" * 64, "trusted_content_hash": "sha256:" + "b" * 64}
            self.approvals[key] = saved
            self.hooks.append(dict(
                pluginId=helper.PLUGIN, source="plugin", sourcePath=str(self.source),
                key=key, enabled=True, trustStatus="trusted",
                currentHash=saved["trusted_hash"] + "/" + saved["trusted_content_hash"],
            ))
        self.inventory = dict(cwd=str(self.home), hooks=self.hooks, warnings=[], errors=[])
        self.client = MagicMock()
        self.ws = self.client.return_value.__enter__.return_value
        self.toml = MagicMock()
        self.toml.loads.return_value = {"hooks": {"state": self.approvals}}
        self.release = release

    def run_helper(self, before_reply=None):
        self.ws.reset_mock()

        def receive(timeout):
            self.assertEqual(timeout, 2)
            seq = json.loads(self.ws.send.call_args.args[0])["id"]
            if seq == 2 and before_reply:
                before_reply()
            result = {1: {}, 2: {"data": [self.inventory]}, 3: {"status": "ok"}}[seq]
            return json.dumps({"id": seq, "result": result})

        self.ws.recv.side_effect = receive
        with patch.object(helper, "ROOT", self.release), patch.object(helper, "control_socket", return_value="local.sock"):
            helper.reload_hooks(self.home, self.client, self.toml)

    def messages(self):
        return [json.loads(call.args[0]) for call in self.ws.send.call_args_list]

    def test_one_empty_batch_after_review(self):
        self.hooks[1]["enabled"] = False
        del self.approvals[self.hooks[1]["key"]]
        self.run_helper()
        self.client.assert_called_once_with("local.sock", open_timeout=2, close_timeout=0.5)
        messages = self.messages()
        self.assertEqual([m["method"] for m in messages],
                         ["initialize", "initialized", "hooks/list", "config/batchWrite"])
        self.assertEqual(messages[2]["params"], {"cwds": [str(self.home)]})
        self.assertEqual(messages[3]["params"], {"edits": [], "reloadUserConfig": True})
        self.assertEqual(self.config.read_text(), "original")

    def test_incomplete_or_stale_evidence_never_reloads(self):
        original = self.hooks[0].copy()
        for change in (
            {"trustStatus": "untrusted"}, {"sourcePath": "wrong-release"},
            {"source": "project"}, {"key": self.hooks[1]["key"]},
            {"currentHash": original["currentHash"].replace("a" * 64, "c" * 64)},
            {"currentHash": original["currentHash"].replace("b" * 64, "c" * 64)},
        ):
            with self.subTest(change=change):
                self.hooks[0] = {**original, **change}
                self.assert_rejected()
        self.hooks[0] = original
        self.assert_rejected(lambda: self.config.write_text("changed"))
        self.config.write_text("original")
        self.assert_rejected(lambda: self.source.write_text("changed"))

    def assert_rejected(self, before_reply=None):
        with self.assertRaises((ValueError, KeyError)):
            self.run_helper(before_reply)
        self.assertNotIn("config/batchWrite", [m["method"] for m in self.messages()])

    def test_partial_or_disabled_inventory_and_missing_approval(self):
        self.inventory["warnings"].append("incomplete")
        self.assert_rejected()
        self.inventory["warnings"].clear()
        self.hooks[:] = [dict(h, enabled=False) for h in self.hooks]
        self.assert_rejected()
        self.hooks[0]["enabled"] = True
        del self.approvals[self.hooks[0]["key"]]
        self.assert_rejected()
        self.hooks.pop(0)
        self.hooks[0]["enabled"] = True
        self.assert_rejected()

    def test_no_retry_for_timeout_or_ambiguous_response(self):
        for reply in (TimeoutError(), '{"id":true,"result":{}}', '{"id":1,"error":{}}',
                      '{"id":9,"result":{}}', '{"method":"notification"}', "invalid"):
            with self.subTest(reply=reply):
                self.ws.reset_mock()
                self.ws.recv.side_effect = [reply] * 32
                with self.assertRaises((TimeoutError, ValueError)):
                    helper.request(self.ws, 1, "config/batchWrite", {})
                self.ws.send.assert_called_once()

    def test_only_private_socket_at_codex_target(self):
        folder = self.home / "app-server-control"
        folder.mkdir(mode=0o700)
        link = folder / "app-server-control.sock"
        base = self.home.parent / f"codex-daemon-{os.geteuid()}"
        base.mkdir(mode=0o700)
        target = base / helper.hashlib.sha256(os.fsencode(link)).hexdigest()
        # Keep the test's Unix address short even on hosts with long temp paths.
        with patch.object(helper, "Path", return_value=self.home.parent), socket.socket(socket.AF_UNIX) as sock:
            previous = Path.cwd()
            try:
                os.chdir(base)
                sock.bind(target.name)
            finally:
                os.chdir(previous)
            target.chmod(0o600)
            link.symlink_to(target)
            self.assertEqual(helper.control_socket(self.home), str(target))
            target.chmod(0o666)
            with self.assertRaises(ValueError):
                helper.control_socket(self.home)
            link.unlink()
            link.symlink_to(base / "other")
            with self.assertRaises(ValueError):
                helper.control_socket(self.home)

    def test_missing_client_reports_recovery_without_reading_user_settings(self):
        run = subprocess.run([sys.executable, "-I", "-B", "-S", str(SCRIPT)],
                             capture_output=True, text=True, env={"CODEX_HOME": str(self.home)})
        self.assertNotEqual(run.returncode, 0)
        self.assertEqual(run.stderr.strip(), "Use Python 3.11+ with websockets.sync installed in the selected environment.")


if __name__ == "__main__":
    unittest.main()
