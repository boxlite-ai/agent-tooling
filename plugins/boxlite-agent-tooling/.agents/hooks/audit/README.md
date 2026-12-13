## TL;DR

This directory holds the Stop-stage verdict gate, both headless audit runners, and the commit/push dossier schema. [Audit tests](../../../tests/audit/) live in the plugin test tree.

## Files

Gates read dossiers; auditors write them. Full contracts: [audit producers](architecture.md#audit-producers).

| File | Called by, with | Result |
| --- | --- | --- |
| [preflight-verdict-check.sh](preflight-verdict-check.sh) | [stop-gate.sh](../stop-gate.sh); `Stop` JSON on stdin | Blocks with findings or allows; consumes the turn dossier. |
| [run-verdict-audit.sh](run-verdict-audit.sh) | The verdict gate, inside the same Stop; `<bookkeeping_path\|-> <session_id> <generation> [session_scope]` | The session's `last-verdict.json`, judged by an independent model CLI. |
| [run-commit-push-audit.sh](run-commit-push-audit.sh) | CI, a plain shell, or an agent on an unidentified host; [preflight-commit-push.sh](../preflight-commit-push.sh) for a delegated Codex push; `<commit\|push> <command>` | `last-audit.json`, the dossier the `commit-push-auditor` subagent also writes. |
| [commit-push-audit.schema.json](commit-push-audit.schema.json) | `codex exec --output-schema` in the commit/push runner | The JSON shape the Codex auditor must answer in. |

## How it works

```mermaid
flowchart TB
  stop_gate["stop-gate.sh"]
  commit_gate["preflight-commit-push.sh"]
  subgraph audit_dir["audit/ · this directory"]
    verdict_gate["preflight-verdict-check.sh"]
    verdict_runner["run-verdict-audit.sh"]
    schema["commit-push-audit<br/>.schema.json"]
    commit_runner["run-commit-push-audit.sh"]
  end
  subgraph agent_host["Agent host · Claude Code or Codex"]
    agent(["Agent"])
    native_auditor["commit-push-auditor"]
  end
  subgraph state_dir[".agents/state/"]
    verdict_dossier[("last-verdict.json")]
    commit_dossier[("last-audit.json")]
  end
  stop_gate e_stop_payload@-->|"Stop JSON"| verdict_gate
  verdict_gate e_run_verdict@-->|"claim needs proof"| verdict_runner
  verdict_runner e_write_verdict@-->|"publishes"| verdict_dossier
  verdict_gate e_check_verdict@-->|"re-entry validates"| verdict_dossier
  commit_gate e_deny@-->|"denies, names next action"| agent
  agent e_spawn_native@-->|"audit action: spawns"| native_auditor
  agent e_run_headless@-->|"audit action: or runs"| commit_runner
  commit_gate e_delegated_push@-->|"delegated Codex push"| commit_runner
  schema e_schema@-.->|"output shape"| commit_runner
  commit_runner e_write_commit@-->|"writes"| commit_dossier
  native_auditor e_write_native@-->|"writes"| commit_dossier
  commit_gate e_check_commit@-->|"retry validates"| commit_dossier
```

1. **Turn end.** When the final turn asks the reader to trust a conclusion, the verdict gate runs `run-verdict-audit.sh` inside the same Stop. It then re-enters itself to validate the new dossier: PASS allows silently; FAIL blocks with findings.
2. **Commit or push.** `preflight-commit-push.sh` denies with an explicit next action; an `audit` action prepares an attempt and supplies the route.
   - Native Start binds the worker; its matching Stop closes the attempt.
   - Git runs only on a fresh, matching PASS, consumed once.

### Native commit/push audit

Native Claude Code or Codex route; the flowchart above shows the headless and delegated Codex push routes.

```mermaid
sequenceDiagram
  autonumber
  participant parent_agent as Parent agent
  participant preflight as Commit/push gate
  participant history as Audit history
  participant task_link as Task link
  participant auditor_control as Lifecycle hooks
  participant auditor as commit-push-auditor
  participant dossier as Dossier
  parent_agent->>preflight: git commit / push
  Note over preflight: no matching PASS dossier
  preflight->>history: open attempt
  preflight->>task_link: write task link
  preflight-->>parent_agent: deny + auditor task
  parent_agent->>auditor: spawn
  auditor->>auditor_control: SubagentStart
  auditor_control->>task_link: bind agent id
  auditor->>dossier: write verdict
  auditor->>auditor_control: SubagentStop
  auditor_control-->>auditor: resume: no dossier/unchecked
  auditor_control->>history: record or ERROR
  parent_agent->>preflight: retry git commit / push
  preflight->>dossier: check + consume PASS
  preflight-->>parent_agent: PASS: allow · FAIL: deny
```

Revalidate this sequence with `.agents/skills/boxlite-visualize/scripts/validate_diagrams.py` on changes to (paths from the plugin root): `.claude/agents/commit-push-auditor.md`, `.agents/hooks/{preflight-commit-push,auditor-control,audit-deadline}.sh`, `.agents/hooks/audit/run-commit-push-audit.sh`, `.agents/lib/{commit-push-stop,audit-reflection,audit-reflection-gate,subagent-identity,auditor-control-state}.sh`, or `hooks/{hooks,codex-hooks,generic-hooks}.json`.

| Gate state | Outcome |
| --- | --- |
| Unchanged FAIL | Can request a bounded review without a newer test receipt. |
| Active worker | `wait`. |
| User Stop or exhausted history | `stop`, without another launch. |
| Named prerequisite missing | Recovery instructions repair it before retrying. |
| Persistent state error | Evidence is preserved; intervention is required. |

- **Bindings:** each dossier is bound to what it judged. A stale turn dossier is discarded; a stale commit/push dossier denies until a fresh audit.
- **Report writes:** the design gate exempts only the matching active auditor's assigned report; other writes retain their design checks ([scope](../../../docs/design-and-pr-gates.md#auditor-report-writes)).
- **Recording:** allowing the write does not approve its contents; the stop handler still validates and records the decision or execution error.
- **Startup:** deadline Start publishes worker ownership synchronously; the asynchronous lifecycle callback monitors the existing record without reopening a stopped worker.
- **Validator:** auditor tasks supply a read-only [candidate validator](../../../scripts/validate-audit-dossier.sh) to catch output errors before delivery. Its success never replaces these parent checks.
- **Contracts:** [action and lifecycle](architecture.md#commitpush-attempts), [bindings](../../../ARCHITECTURE.md#boundaries), [Stop decisions](architecture.md#stop-gate-decisions), and [state files](state.md#state-files).

## Runners

### POSIX FIFO descriptor ownership

The shared process-group helper owns descriptors 12–17 during setup; callers must leave them available.

| Descriptors | Purpose | Lifetime |
| --- | --- | --- |
| 12 / 13 | Controller reads requests / supervisor writes requests | Close the writer to notify the controller |
| 14 / 15 | Supervisor reads lifetime / controller holds its writer | Controller exit produces EOF for the supervisor |
| 16 / 17 | Temporary read/write FIFO bootstrap handles | Close before launching the process group, including on setup failure |

Bash 3.2 can use 10/11 to restore a redirected function's stdin, so bootstrap handles avoid those slots.
Keep the final readers read-only: reusing them as read/write bootstraps can retain writers and suppress cancellation EOF.
The [controller regression suite](../../../tests/audit/audit-process-group.test.sh) checks redirected startup, restored stdin, real channel traffic, EOF and failure cleanup.

### Verdict runner

`run-verdict-audit.sh` selects the invoking host's auditor, with the
[boxlite-verdict-audit](../../skills/boxlite-verdict-audit/SKILL.md) as its complete procedure:

1. `VERDICT_AUDITOR_CMD`
2. `hook_host_kind`, shared with native subagent dispatch:
   - Claude Code uses `claude -p --safe-mode`; Codex uses read-only `codex exec` with hooks disabled.
   - The Claude route grants its auditor tools with `--allowedTools`, not only `--tools`.
   - Why: safe mode ignores user/project permission settings and print mode has no approver, so an ungranted `Write` leaves the auditor without a dossier.
3. Unknown hosts try Claude, then Codex.
4. No matching CLI: exit 2. A known host never falls through to another provider.

Inputs:

- **Task:** supplies parent session ID, host, repository, request time, and dossier bindings.
- **Transcript:** the auditor discovers it using the skill's host hints or its own investigation, verifies parent identity, and revalidates a fixed evidence boundary.
- **Bookkeeping:** the first runner argument supplies bounded bookkeeping only; `-` marks it unavailable. For example, a native auditor can receive a parent session ID without any transcript path.
- **Unknown hosts:** discovery does not change how the independent auditor is launched.

### Host routing and classifier

Manifests set `BOXLITE_HOOK_HOST` ([variables](#configuration)); [provider selection](architecture.md#provider-selection) owns routing, classifier sandbox, and Codex lookup rules.

- **Classifier:** Claude Haiku on Claude Code, the default Codex model on Codex; unknown hosts use Claude or the regex fallback.
- **Fallback:** a missing or failed classifier uses the regex fallback; a failed auditor remains an audit failure.
- **Limits:** binary discovery and execution share a 20-second capture deadline and 4096-byte output limit.

### Commit/push runner

`run-commit-push-audit.sh` runs `codex exec` under these rules:

| Concern | Rule |
| --- | --- |
| Scratch | A private writable scratch directory; `TMPDIR` stays inside it; removed on exit. |
| Repository and inputs | Read-only; general temporary-directory grants are disabled. |
| Hooks and user config | Disabled. |
| Network | Allowed, for the authenticated design reader. |
| Commit tests | Reconstruct the captured index tree, even when working files differ. |
| Push tests | Use the validated context's new commit trees. |
| Publication | Recheck the index tree; reject an answer malformed or bound to another branch, HEAD, diff, command, or subject. |
| `mktemp` | Default calls use a private scratch adapter, because Darwin can ignore `TMPDIR`; explicit templates keep host behavior. |
| `PATH` | Each shell command prepends the private bin directory, so login-shell ordering cannot pick the system default. |
| Design reader | Run `design-doc.sh show <repo-root>` from scratch; the target still checks its worktree and branch binding. |
| Test evidence | Host receipts, complete native execution records, or safe reruns must establish the tested tree and command completion. |
| Parent identity | Hints support transcript discovery; missing execution proof still blocks approval. |

The commit/push gate prints this command for hosts it cannot identify:

```sh
AUDITOR_SESSION_SCOPE=<scope> AUDITOR_PROMPT_EPOCH=<epoch> CODEX_COMMIT_PUSH_AUDIT_MODE=agentic \
  bash <plugin-root>/.agents/hooks/audit/run-commit-push-audit.sh commit '<target command>'
```

It prints `codex audit commit: PASS` or `FAIL`; findings go to stderr.

### POSIX controller descriptors

Both headless runners use the [shared controller](../../lib/audit-process-group.sh) on macOS and Linux, including macOS Bash3.2.
Startup requires readable, searchable `/dev/fd` and unused descriptors12–17; unavailable inspection or an occupied handle fails before FIFO creation.

```text
inspect free12–17 → bootstrap16/17 → directional request12/13 + lifetime14/15 → close bootstrap → unlink FIFOs
```

The parent-shell check sees Bash's close-on-exec redirection backups, which a child inspection would miss.
It preserves caller handles and reports the occupied descriptor instead of waiting on a FIFO without its bootstrap writer.
Request-writer closure still initiates shutdown; lifetime EOF still requires controller exit, followed by survivor verification.

### Exit codes

| Exit | `run-verdict-audit.sh` | `run-commit-push-audit.sh` |
| --- | --- | --- |
| 0 | Dossier published | PASS dossier written |
| 1 | Audit ran; no valid dossier | FAIL dossier written, including `Internal:` runner failures |
| 2 | Could not start: no runner, bad arguments, a held lock, or history needing recovery | Setup or state-publication error |
| 130 | A newer prompt or INT canceled it | INT |
| 143 | TERM, or the audit lease was lost | TERM |

## Configuration

Headless classification and both runners read the optional user file
`${XDG_CONFIG_HOME:-$HOME/.config}/boxlite-agent-tooling/network.json`. For example:

```json
{"HTTPS_PROXY":"http://proxy.example.com:8080","NO_PROXY":"localhost,127.0.0.1"}
```

- **File:** user-owned, regular, at most 8 KiB, and not group/world writable.
- **Keys:** only standard proxy keys are accepted. Inherited routing settings, including empty values, take precedence.
- **When:** configure the user file when a GUI or background host does not inherit shell exports.
- **Never evaluated:** repository files and PAC programs.
- **Diagnostics:** each runner records route, child/runner exit status, elapsed seconds, outcome, and a credential-masked stderr tail in the session's `audit-diagnostics.jsonl`.

### Auditor model and effort

[`auditor-models.tsv`](../../auditor-models.tsv) maps each auditor and host to a model and effort ([#474](https://github.com/boxlite-ai/agent-tooling/issues/474)).

| Rule | Behavior |
| --- | --- |
| Rows | Read by the headless runners and the quick check; agent frontmatter must match the Claude Code rows (`tests/audit/auditor-model.test.sh`). |
| `unset` | Sends no flag, as before the table; each row becomes explicit in its own change after its replay. |
| Failures | A missing table or row, an empty or malformed cell, or a duplicate row stops the route; it never falls back to a CLI default. |
| Claude Code | `--model`/`--effort`; a pinned effort runs without `CLAUDE_CODE_EFFORT_LEVEL`, and diagnostics name the dropped value. |
| Codex | `-c model=` and `-c model_reasoning_effort=` after `--ignore-user-config`. |
| `VERDICT_AUDITOR_CMD` | Receives `AUDITOR_MODEL`/`AUDITOR_EFFORT`; a dossier may echo them as `auditor_model`/`auditor_effort`, and a differing echo has no authority. |
| Diagnostics | Each record carries `auditor`: model, effort, source, whether the pair was observed, and on the Claude route `resolved_model`, the model the CLI ran behind a name like `sonnet`. |

Rows changed after replays:

| Row | Setting | Evidence |
| --- | --- | --- |
| `verdict-auditor`, Claude Code | `claude-sonnet-5` at `low` | [14 replays on 2026-11-15](https://github.com/boxlite-ai/agent-tooling/issues/474#issuecomment-6882184780): `low` published a dossier on 3 of 4 turns, `medium` on 1 of 4, `xhigh` on 0 of 4 |
| `verdict-auditor`, Claude Code | `sonnet` at `low` | [Design #643](https://github.com/boxlite-ai/agent-tooling/issues/643), 2026-11-17, against `claude-sonnet-5`: published on 3 of 3 real turns vs 2 of 3, in 58–79 s vs 157–197 s; both caught a planted false claim 3 of 3 |
| `verdict-classifier`, Claude Code | `haiku` at `low` | Design #643, 56 real turn-ending messages against `claude-haiku-4-5-20251001`: 0 vs 5 unparsable or timed-out answers; median 3.3 s vs 6.8 s |

Model cells use family names, which follow each new generation; a row changes only after a replay like those above.
The #474 gap, a planted claim missed at `low` within 180 seconds, did not recur in the #643 replays.

- **Diagnostic limits:** each tail is at most 4 KiB; the shared log rotates at its existing 1 MiB bound. Stop errors name this local file. Diagnostics never grant dossier authority.

| Variable | Read by | Default | Effect |
| --- | --- | --- | --- |
| `BOXLITE_HOOK_HOST` | Shared host detector | `unknown` | Set by each manifest: `claude`, `codex`, or `unknown`; invalid nonempty exported values yield unknown. Routing metadata only. |
| `VERDICT_AUDITOR_CMD` | `run-verdict-audit.sh` | unset | Replaces the model CLI; reads the audit prompt on stdin and must write the requested dossier. |
| `VERDICT_AUDITOR_MODEL` | `run-verdict-audit.sh` | Table row | Overrides the `claude -p` route's model; diagnostics record it as an override. |
| `VERDICT_AUDITOR_TIMEOUT` | Native deadline hook, `run-verdict-audit.sh` | `180` seconds | Investigation, 1–3480. All headless routes add `min(60, budget)` seconds to record. Claude defaults: record 180 s, interrupt 210 s if undelivered, hard stop 240 s. Startup/cleanup add elapsed time. No valid report remains an execution error. When the runner's own hard stop ends the audit, Stop ends the reply with a "not independently verified" notice unless an earlier FAIL or open finding holds it. |
| `COMMIT_PUSH_AUDITOR_TIMEOUT` | `preflight-commit-push.sh`, `run-commit-push-audit.sh` | `900` seconds | Native investigation: 1–9999; headless: 1–3480 plus `min(60, budget)` record seconds. At deadline, no confirmed blockers means PASS with unchecked advisories; known blockers stay FAIL. Native hooks allow recording and owned-task cleanup. |
| `DESIGN_AUDITOR_TIMEOUT` | `preflight-design-doc.sh` | `900` seconds | Design review-worker deadline; past it, record the result with unverified work disclosed. |
| `CODEX_BIN` | Both runners and Stop classifier | `codex` on `PATH`, then the macOS app bundle | Codex binary; does not override host selection. |
| `CODEX_COMMIT_PUSH_AUDIT_MODE` | `run-commit-push-audit.sh` | `agentic` | `local` runs offline checks, for tests and diagnostics only. |
| `AUDITOR_SESSION_SCOPE`, `AUDITOR_PROMPT_EPOCH` | `run-commit-push-audit.sh` | unset | Name the session whose subject-keyed history the audit uses; the gate's command sets both, and the runner refreshes the epoch for lifecycle records. |
| `VERDICT_CLASSIFIER_CMD` | `preflight-verdict-check.sh` | Current host's CLI | Replaces triage: turn text on stdin, `YES` or `NO` on stdout. `false` forces the pattern fallback. |
| `VERDICT_EXTRACTOR_CMD` | `preflight-verdict-check.sh` | unset | Reads an unsupported transcript format: `$1` is the path; stdout is the turn text. |
| `VERDICT_GATE_HARD_BLOCK` | `preflight-verdict-check.sh` | `1` | `0` turns blocks into human-only notes, for rollback only. |
| `COMMIT_WRITING_CHECK` | `scripts/writing-structure.sh` | `1` | `0` skips the staged-Markdown structure check before commit audits; for rollback, and for gate tests that run in the developer's checkout. |

## Commit/push retry choices

From the third FAIL/ERROR round, a loop that is not [converging](../../../docs/design-and-pr-gates.md#design-audit-loop) asks for **Reflect again (Recommended)** or **Stop**; five-minute silence selects reflection, never approval.

- A converging loop needs only its reflection before the next audit.
- A stalled loop gets its [referee](../../../docs/design-and-pr-gates.md#commit-and-push-referee) before this question on the native gate.
- A loop still stuck after it, with only high findings, [proceeds as UNRESOLVED](../../../docs/design-and-pr-gates.md#commit-and-push-forced-continuation) instead of asking.

- Retain history, submit current reflection, fix/test, then obtain a fresh audit; further non-converging failures ask again within eight-failure/sixteen-attempt/storage limits.
- Use the managed question or standalone `commit-audit-decision: <request-id> <Reflect again|Stop>`; push uses `push-audit-decision:`.
- Stale/mixed answers follow ordinary cancellation; Stop keeps Git blocked; later explicit task instructions start a new prompt context.

## Tests

Run suites as [Contributing](../../../CONTRIBUTING.md#validation) describes, for example `make test:plugin TEST_FILTER=audit/`.

| Suite | Covers |
| --- | --- |
| [full-transcript.test.sh](../../../tests/audit/full-transcript.test.sh) | Parent-context handoff without a transcript path, known/unknown hosts, complete evidence access through stubs, bounded history, and cleanup. |
| [audit-runtime.test.sh](../../../tests/audit/audit-runtime.test.sh) | Child failures, bounded diagnostics, user proxy configuration, and equivalent count wording through public script boundaries. |
| [audit-retention.test.sh](../../../tests/audit/audit-retention.test.sh) | Status prompts retain unchanged work; changed bindings cancel; old results cannot approve new turns. |
| [preflight-verdict-check.test.sh](../../../tests/audit/preflight-verdict-check.test.sh) | Verdict gate: triage, dossier bindings, consumption, and re-entry. |
| [run-verdict-audit.test.sh](../../../tests/audit/run-verdict-audit.test.sh) | Verdict runner: auditor selection, exit codes, freshness, and cancellation. |
| [stop-host-routing.test.sh](../../../tests/audit/stop-host-routing.test.sh) | Both Stop stages: host selection, overrides, unavailable providers, and bounded Codex discovery. |
| [run-verdict-audit-retry.test.sh](../../../tests/audit/run-verdict-audit-retry.test.sh) | Same-generation retries with history and publication interference. |
| [run-commit-push-audit.test.sh](../../../tests/audit/run-commit-push-audit.test.sh) | Commit/push runner: sandbox flags; malformed or unbound answers land on FAIL. |
| [preflight-commit-push.test.sh](../../../tests/audit/preflight-commit-push.test.sh) | [../preflight-commit-push.sh](../preflight-commit-push.sh): command matching and dossier checks. |
| [commit-push-attempt.test.sh](../../../tests/audit/commit-push-attempt.test.sh) | Hook-prepared commit/push attempts and the `SubagentStop` check that closes them. |
| [cancel-verdict-audit.test.sh](../../../tests/audit/cancel-verdict-audit.test.sh) | [../cancel-verdict-audit.sh](../cancel-verdict-audit.sh): new-prompt revocation, unsafe requests, and internal notifications. |
| [auditor-override.test.sh](../../../tests/audit/auditor-override.test.sh) | [../auditor-control.sh](../auditor-control.sh): auditor escalation and prompt-scoped overrides. |
| [record-test-run.test.sh](../../../tests/audit/record-test-run.test.sh) | [../record-test-run.sh](../record-test-run.sh): which commands leave test-run receipts. |

### Auditor test isolation

- Use utility-only fixture PATH and explicit auditor stubs; add utilities individually, never restore host PATH.
- Integration cases provide fake CLIs; absent-runner cases omit them; unavailable `CODEX_BIN` disables desktop discovery, and sentinels catch unintended model calls.
- Select each newly created receipt by invocation; keep selection state ignored, because timestamp/PID sorting can choose old receipts or tracked helpers alter bindings.
- Wait for `watch_start` before TERM; preserve FIFO's two-second replacement bound and give the next audit its own deadline/published-finding assertion.
- Check prompt composition and budgets with [subagent](../../../tests/lib/subagent.test.sh) and [runtime prompt](../../../tests/scripts/runtime-prompts.test.sh) tests.
