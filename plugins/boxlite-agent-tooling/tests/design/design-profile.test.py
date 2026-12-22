"""Check actual snapshot framing, pinned files, and generated host profiles."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
PLUGIN = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("profiles", PLUGIN / "scripts/design-worker.py")
worker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(worker)
class Profiles(unittest.TestCase):
    def test_exact_snapshot_includes_trailing_newline(self):
        first=worker.snapshot({"body":"design", "log":"", "log_present":False})
        second=worker.snapshot({"body":"design\n", "log":"", "log_present":False})
        self.assertEqual(first["content_sha256"],hashlib.sha256(b"design").hexdigest())
        self.assertEqual(first["content_sha256"],second["content_sha256"])
        self.assertNotEqual(first["snapshot_sha256"],second["snapshot_sha256"])
        logged=worker.snapshot({"body":"design", "log":"", "log_present":True})
        self.assertNotEqual(first["content_sha256"],logged["content_sha256"])
        for body in ("a"*32001, "a\0b"):
            with self.assertRaises(ValueError): worker.snapshot({"body":body,"log":"","log_present":False})
    def test_pinned_inputs_are_regular_files(self):
        with tempfile.TemporaryDirectory() as temporary:
            root=Path(temporary);target=root/"input";target.write_bytes(b"source")
            self.assertEqual(worker.file_hash(target),hashlib.sha256(b"source").hexdigest())
            link=root/"link";link.symlink_to(target)
            with self.assertRaises(OSError): worker.file_hash(link)
            if os.name!="nt":
                fifo=root/"fifo";os.mkfifo(fifo)
                with self.assertRaises(ValueError):worker.file_hash(fifo)
    def test_restricted_host_profiles(self):
        policy={"models":{"codex":"fixture","claude":"fixture"}}
        for host in ("codex","claude"):
            with self.subTest(host=host),tempfile.TemporaryDirectory() as temporary:
                root=Path(temporary)
                argv=worker.command(host,"/fixture/cli",root,["python3","broker.py"],{"type":"object"},policy)
                if host=="claude":
                    self.assertEqual(argv[argv.index("--tools")+1],"")
                    self.assertIn("--strict-mcp-config",argv)
                    self.assertEqual(json.loads((root/"settings.json").read_text())["disableAllHooks"],True)
                else:
                    self.assertIn("--ignore-user-config",argv)
                    self.assertIn('web_search="disabled"',argv)
                    model=json.loads((root/"models.json").read_text())["models"][0]
                    self.assertEqual(model["shell_type"],"disabled")
                    self.assertIsNone(model["apply_patch_tool_type"])
    def test_auditor_rules_inline_the_visuals_policy(self):
        # Design #633: the auditor reads only inlined rules, so a path reference cannot reach it.
        captured={"snapshot":{"body":"design","content_sha256":"0"*64},"request":{},"state":{},
                  "root":"/fixture","url":"https://example.invalid/design"}
        task=worker.task_text(captured,"auditor",0,[])
        self.assertNotIn("{{plugin_root}}",task)
        policy=(PLUGIN/"guidance/visuals.md").read_text()
        self.assertIn(policy.strip().splitlines()[-1],task)

    def test_bug_history_in_review_tasks(self):
        captured = {"snapshot": {"body": "design", "content_sha256": "0" * 64},
                    "request": {}, "state": {}, "root": "/fixture", "url": "https://example.invalid/design"}
        audit = worker.task_text(captured, "auditor", 0, []).split("# This run")[0]
        captured["request"] = {"verdict": "PASS", "findings": [], "advisories": []}
        advice = worker.task_text(captured, "advisor", 0, []).split("# This run")[0]
        for task in (audit, advice):
            for skill in ("boxlite-design-doc", "boxlite-research"):
                standard = (PLUGIN / ".agents/skills" / skill / "SKILL.md").read_text()
                self.assertEqual(task.count(standard), 1)
            self.assertNotIn("{{plugin_root}}", task)
        research = audit.split("Assigned standard boxlite-design-doc:")[1].split("\n## Design\n")[0]
        self.assertIn("boxlite-research", research)
        for rule in ("Bug history (fixes only)", "mixed changes", "Git history",
                     "open and closed issues", "reverts", "Problem or Lessons"):
            with self.subTest(rule=rule):
                self.assertIn(rule, research)
        severity = "Skipped investigation or omitted material findings are high"
        self.assertIn(severity, audit)
        self.assertIn("An unknown origin alone is not a gap", audit)
        self.assertNotIn(severity, advice)
if __name__ == "__main__": unittest.main()
