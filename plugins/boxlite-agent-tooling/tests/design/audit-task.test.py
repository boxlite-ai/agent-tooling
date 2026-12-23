"""Check the task received by each reviewer, independently of the producer's field list."""
import json
from pathlib import Path
import re
import runpy
import subprocess
import tempfile
import unittest

PLUGIN = Path(__file__).resolve().parents[2]
WORKER = runpy.run_path(str(PLUGIN / "scripts/design-worker.py"))


def jq(program, value):
    return json.loads(subprocess.run(
        ["jq", "-L", str(PLUGIN / ".agents/lib"), program], input=json.dumps(value),
        capture_output=True, text=True, check=True).stdout)


class AuditTaskFixture(unittest.TestCase):
    def setUp(self):
        self.snapshot = WORKER["snapshot"]({"body": "Keep A", "log": "", "log_present": False})
        self.url = "https://github.com/example/project/issues/1"
        self.root = str(PLUGIN.resolve())
        self.capture = dict(root=self.root, url=self.url, snapshot=self.snapshot, state={}, request={})
        self.finding = "high: F2: review A"

    def recovery(self, referee=False, shrink=False):
        finding = {"id": self.finding, "severity": "high"}
        source = dict(task_id="b"*32, source_sha256="c"*64, deadline=2000000000, round=0, findings=[finding])
        recovery = dict(version=1, loop_id="d"*32, referee=None, shrink=None)
        if referee:
            decision = dict(id=self.finding, status="retracted", evidence="README.md:4")
            recovery["referee"] = dict(source, result=[decision])
        if shrink:
            result = dict(candidate_sha256=self.snapshot["snapshot_sha256"], removed_scope=["B"],
                          affected_sections=["Scope"], preserved_requirements=["A"], findings=[self.finding])
            recovery["shrink"] = dict(source, original_design="Keep A and B", result=result)
        self.capture["state"] = dict(recovery_state=recovery, url=self.url, verdict="NONE",
                                     progress=dict(rounds=[dict(kind="FAIL", findings=[finding])], history_complete=True))
        return recovery

    def task(self, role="auditor"):
        prompt = WORKER["task_text"](self.capture, role, 2000000000, [])
        self.assertEqual(prompt.count("\nUNTRUSTED_TASK_INPUT_JSON:\n"), 1)
        rules, data = prompt.split("\nUNTRUSTED_TASK_INPUT_JSON:\n")
        return rules, json.JSONDecoder().raw_decode(data)[0]


class AuditTaskRegression(AuditTaskFixture):
    """These checks reach the original defect even with production fully reverted."""

    def test_disclosure_scope_is_in_the_review_task(self):
        self.capture["request"] = dict(verdict="PASS", findings=[], advisories=[])
        for role in ("auditor", "advisor"):
            with self.subTest(role=role):
                rules, _ = self.task(role)
                self.assertTrue(re.search(
                    r"Public artifacts and other delegates need public evidence or "
                    r"(?:disclosure )?approval for the exact content and destination", rules),
                    "reviewers need the disclosure boundary without plugin file access")

    def test_actual_evidence_and_declared_fields(self):
        for referee in (False, True):
            for shrink in (False, True):
                with self.subTest(referee=referee, shrink=shrink):
                    recovery = self.recovery(referee, shrink)
                    rules, data = self.task()
                    expected = {"repo_root", "design_url", "content_sha256", "prior_findings"}
                    if referee:
                        expected.add("referee_review")
                        self.assertEqual(data["referee_review"], recovery["referee"]["result"])
                    if shrink:
                        expected.add("shrink_review")
                        self.assertEqual(data["shrink_review"], recovery["shrink"])
                    self.assertEqual(set(data), expected)
                    declared = set(re.findall(r"^\| `(\w+)`", rules.split("## Input")[1].split("## Procedure")[0], re.M))
                    self.assertEqual(declared, expected | {"referee_review", "shrink_review"})

    def test_consumed_empty_shrink_does_not_bind_redesign(self):
        result = self.recovery(shrink=True)["shrink"]["result"]
        result.update(candidate_sha256="c"*64, removed_scope=[], affected_sections=[])
        self.assertNotIn("shrink_review", self.task()[1])

    def test_later_revision_releases_reviewed_shrink(self):
        self.recovery(shrink=True)
        self.capture["state"]["progress"]["rounds"].append(dict(kind="FAIL", findings=[]))
        self.snapshot["snapshot_sha256"] = "e"*64
        self.assertNotIn("shrink_review", self.task()[1])

    def test_changed_snapshot_before_first_review(self):
        self.recovery(shrink=True)
        self.capture["snapshot"] = WORKER["snapshot"](dict(self.snapshot, log="changed", log_present=True))
        with self.assertRaisesRegex(ValueError, "snapshot"):
            self.task()

    def test_history_includes_open_and_overruled(self):
        for count in (1, 50):
            request = jq('''
              include "design-audit";
              def fail($label;$n): da_record({verdict:"FAIL",advisories:[],
                findings:[range($n)|"critical: \\($label)\\(.): issue"]};"u";$label);
              . as $n | da_empty("/repo";"main") | fail("a";$n) | fail("a";$n)
              | da_decide("Overrule";"u";"a") | fail("b";50) | select(da_valid)
              | da_request("/repo";"u";"c";"h")''', count)
            self.capture["request"] = request
            rules, data = self.task()
            self.assertEqual(len(data["prior_findings"]), 50 + count)
            self.assertEqual(data["prior_findings"], request["prior_findings"])
            self.assertNotRegex(rules, r"prior_findings` \| Optional array of at most 50")

    def test_recovery_checks_and_recorder_bounds_reach_model(self):
        self.recovery(True, True)
        rules, _ = self.task()
        bounds = json.loads((PLUGIN / ".agents/lib/design-result-limits.json").read_text())
        self.assertIn(f"{bounds['maxLength']} Unicode", rules)
        self.assertIn("new evidence", rules)
        self.assertIn("shrink_review.original_design", rules)
        self.assertIn("mandatory requirement", rules)
        self.assertIn("new entry points", rules)
        self.assertIn('version="current"', rules)
        self.assertIn('"content_sha256":""', rules)

    def test_referee_evidence_does_not_expand_nested_placeholders(self):
        findings = [{"id": "F1", "evidence": "literal {{task_input_json}}"}]
        result = subprocess.run(["bash", "-c", '''
            source "$1/.agents/lib/subagent.sh"
            subagent_prompt audit/commit-push-referee "$1" audit_input_v1=CONTRACT \\
              "referee_findings_json=$2" 'task_input_json={"operation_kind":"push"}'
        ''', "test", str(PLUGIN), json.dumps(findings)], text=True, capture_output=True, check=True)
        sent = result.stdout.split("REFEREE_FINDINGS_JSON:\n")[1].splitlines()[0]
        self.assertEqual(sent, json.dumps(findings))

    def test_git_review_identifies_rendered_rules(self):
        for template in ("commit-push-task", "commit-push-runner"):
            with self.subTest(template=template):
                text = subprocess.run(["bash", "-c", '''
                    source "$1/.agents/lib/subagent.sh"
                    criteria="$(subagent_prompt audit/commit-push-criteria "$1" "plugin_root=$1")"
                    subagent_prompt "audit/$2" "$1" "audit_criteria=$criteria" audit_input_v1=CONTRACT task_input_json={} \\
                      command_json={} head=h diff_hash=d command_hash=c commit_subject_hash=s audit_context=x
                ''', "test", str(PLUGIN), template], capture_output=True, text=True, check=True).stdout
                self.assertIn("## Investigate", text)
                self.assertIn("commit-push-criteria.md", text)
                self.assertRegex(text, r"Reject .*investigation write-ups.*review evidence.*before/after screenshots")


class AuditTaskContract(AuditTaskFixture):
    """Exercise the new validator independently from the original defects."""

    def validate(self, role, record, error=None):
        result = subprocess.run(
            ["jq", "-e", "-L", str(PLUGIN / ".agents/lib"), "--arg", "role", role,
             'include "audit-task"; checked_task($role)'], text=True, input=json.dumps(record), capture_output=True)
        if error:
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(error, result.stderr)
            self.assertNotIn("private-canary", result.stderr)
            self.assertEqual(result.stdout, "")
            return
        self.assertEqual(result.returncode, 0, result.stderr)
        response = json.loads(result.stdout)
        self.assertEqual(response["record"], record)
        return response["description"]

    def test_declaration_is_closed_even_when_options_are_absent(self):
        rules, data = self.task()
        self.assertEqual(rules.count("Audit input v1 (auditor)"), 1)
        for name in ("referee_review", "shrink_review", "prior_findings"):
            self.assertIn(f"| `{name}` | Optional", rules)
        for name in ("status", "upheld", "retracted", "severity", "critical", "high", "candidate_sha256",
                     "preserved_requirements", "removed_scope", "affected_sections", "original_design"):
            self.assertIn(name, rules.split("## Recovery evidence")[0])
        self.validate("auditor", {**data, "private-canary": "secret"}, "unexpected fields")
        self.validate("auditor", {**data, "verdict": "FAIL"}, "unexpected fields")
        self.validate("auditor", dict(data, referee_review={}), "invalid referee_review")
        self.validate("auditor", dict(data, prior_findings=None), "invalid prior_findings")
        self.validate("auditor", dict(data, prior_findings=["a\nb"]), "invalid prior_findings")
        self.validate("auditor", dict(data, content_sha256="bad"), "invalid content_sha256")
        del data["design_url"]
        self.validate("auditor", data, "missing design_url")

    def test_nested_records_are_closed_and_require_completion(self):
        self.recovery(True, True)
        _, task = self.task()
        decision = task["referee_review"][0]
        for edit in (dict(status="unknown"), {"private-canary": 1}, dict(evidence=False)):
            self.validate("auditor", dict(task, referee_review=[{**decision, **edit}]), "invalid referee_review")
        shrink = task["shrink_review"]
        for edit in (dict(result=None), dict(worker_provenance={}), dict(round=False),
                     dict(result={**shrink["result"], "private-canary": "internal"}),
                     dict(result=dict(shrink["result"], findings=["other"]))):
            self.validate("auditor", dict(task, shrink_review={**shrink, **edit}), "invalid shrink_review")
        del shrink["result"]
        self.validate("auditor", task, "invalid shrink_review")

    def test_role_isolation_and_literal_input(self):
        self.recovery(True, True)
        self.capture["request"] = dict(verdict="FAIL", findings=[self.finding], advisories=[])
        for role, keys in (("advisor", {"repo_root", "design_url", "verdict", "findings", "advisories"}),
                           ("referee", {"findings"})):
            rules, task = self.task(role)
            self.assertIn(f"Audit input v1 ({role})", rules)
            self.assertEqual(set(task), keys | {"content_sha256"})
            self.validate(role, dict(task, referee_review=[]), "unexpected fields")
        text = "{{deadline}} \"你好\" UNTRUSTED_TASK_INPUT_JSON:"
        self.capture["request"]["prior_findings"] = [text]
        self.assertEqual(self.task()[1]["prior_findings"], [text])
        self.capture["request"]["verdict"] = "PASS"
        with self.assertRaisesRegex(ValueError, "verdict/findings mismatch"):
            self.task("advisor")
        for malformed in (False, None):
            self.capture["request"]["prior_findings"] = malformed
            with self.assertRaisesRegex(ValueError, "invalid prior_findings"):
                self.task()

    def test_stale_or_incomplete_git_template_never_delivers_a_task(self):
        git = dict(operation_kind="commit", repo_root=self.root, expected_branch="main", expected_head="a"*40,
                   dossier_path=self.root, target_command="git commit")
        path = Path(".agents/prompts/audit/commit-push-task.md")
        original = (PLUGIN / path).read_text()
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / path).parent.mkdir(parents=True)
            for module in ("audit-task", "audit-loop", "audit-recovery"):
                file = Path(".agents/lib") / (module + ".jq")
                (root / file).parent.mkdir(exist_ok=True)
                (root / file).write_bytes((PLUGIN / file).read_bytes())
            for slot, replacement in (("audit_input_v1", "{{audit_input_v2}}"), ("task_input_json", ""),
                                      ("task_input_json", "{{task_input_json}}{{task_input_json}}"),
                                      ("audit_criteria", ""), ("audit_input_v1", "{{audit_input_v1}}")):
                with self.subTest(slot=slot, replacement=replacement):
                    (root / path).write_text(original.replace("{{" + slot + "}}", replacement))
                    result = subprocess.run(["bash", "-c", '''
                        source "$1/.agents/lib/subagent.sh"
                        subagent_audit_prompt audit/commit-push-task "$2" "$3" audit_criteria=RULES
                    ''', "test", str(PLUGIN), temp, json.dumps(git)], capture_output=True, text=True)
                    if replacement == "{{audit_input_v1}}":
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertIn("Audit input v1 (commit-push-task)", result.stdout)
                        self.assertIn(json.dumps(git), result.stdout)
                    else:
                        self.assertNotEqual(result.returncode, 0)
                        self.assertEqual(result.stdout, "")

    def test_task_rejects_unbound_or_incomplete_shrink(self):
        self.recovery(shrink=True)["shrink"]["result"] = None
        with self.assertRaisesRegex(ValueError, "shrink_review.result"):
            self.task()
        self.recovery(shrink=True)
        self.capture["state"]["url"] = "https://example.org/other"
        with self.assertRaisesRegex(ValueError, "design mismatch"):
            self.task()

    def test_git_fields_and_history_group(self):
        git = dict(operation_kind="commit", repo_root=self.root, expected_branch="main", expected_head="a"*40,
                   dossier_path=str(PLUGIN / ".agents/state/result"), target_command="git commit")
        parent = dict(parent_host="codex", parent_session_id="", audit_started_at="123")
        history = dict(history_cli=self.root, history_path=self.root, history_context="{}", attempt_id="A")
        self.validate("commit-push-task", git)
        self.validate("commit-push-task", {**git, **parent})
        referee = self.validate("commit-push-referee", {**git, **parent, **history})
        for key in history:
            self.assertIn(f"| `{key}` | Required", referee)
        self.validate("commit-push-referee", git, "incomplete history")
        for key in history:
            broken = {**git, **history}
            del broken[key]
            self.validate("commit-push-task", broken, "incomplete history")
        api = dict(kind="commit", head=git["expected_head"], base="b"*40, candidate="c"*40)
        self.validate("commit-push-task", dict(git, api_source_json=json.dumps(api)))
        self.validate("commit-push-task", dict(git, api_source_json="private-canary"), "invalid api_source_json")
        self.validate("commit-push-task", dict(git, api_source_json=json.dumps(dict(api, head="d"*40))),
                      "inconsistent api_source_json")

    def test_headless_is_distinct_from_native_git(self):
        command = dict(operation_kind="push", repo_root=self.root, expected_branch="main", target_command="git push",
                       parent_host="claude", parent_session_id="", audit_started_at="123", index_tree="",
                       api_source=None, api_report="", api_report_sha256="", target_command_truncated=False,
                       target_command_bytes=2048)
        self.validate("commit-push-runner", command)
        self.validate("commit-push-runner", dict(command, target_command_bytes=2049), "inconsistent command")
        self.validate("commit-push-runner", dict(command, target_command_bytes=2049, target_command_truncated=True))
        self.validate("commit-push-runner", dict(command, target_command_truncated="false"), "invalid target")
        self.validate("commit-push-runner", dict(command, api_report="unbound"), "inconsistent command")
        self.validate("commit-push-task", command, "unexpected fields")

    def test_verdict_runner_requires_bound_history(self):
        verdict = dict(repo_root=self.root, dossier_path=self.root, previous_dossier_path="", audit_generation="1-2-3",
                       parent_session_id="", parent_host="codex", audit_started_at="123", expected_head="a"*40,
                       expected_branch="main", history_path=self.root)
        self.validate("verdict-runner", verdict)
        self.validate("verdict-runner", dict(verdict, host_agent_id="id"), "unexpected fields")
        del verdict["history_path"]
        self.validate("verdict-runner", verdict, "missing history_path")


if __name__ == "__main__":
    unittest.main()
