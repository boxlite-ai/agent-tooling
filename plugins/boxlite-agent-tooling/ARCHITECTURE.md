# Architecture

## TL;DR

Local gates for Claude Code, Codex, and generic Copilot validate bound evidence from independent auditors before allowing supported actions.

## Entry points

```mermaid
flowchart LR
    H[Host event or Git operation] --> G[Gate]
    G -->|Needs evidence| A[Agent dispatches auditor]
    A --> D[Bound dossier]
    D --> G
    G -->|Valid authority| C[Continue]
    G -->|Missing, failed, or stale| R[Resolve and retry]
```

Host manifests: `hooks/hooks.json` (Claude), `hooks/codex-hooks.json` (Codex), and `hooks/generic-hooks.json` (Codex events, unknown host); `hooks/omp-bridge.mjs` maps OMP events onto the generic routes with unknown identity.

| Event | Script | Contract |
| --- | --- | --- |
| Fresh `SessionStart` or new OMP session | `.agents/hooks/session-research.sh` | Deliver the [research reminder](hooks/README.md#session-research-reminder) as model context without launching a search or blocking the session. |
| `UserPromptSubmit` | `.agents/hooks/cancel-verdict-audit.sh` | Record PR review choices from chat or Codex questions. Revoke old authority. Unchanged audit work may finish as prior evidence. A human prompt ends ordinary-question deadlines. |
| Question `PreToolUse`, Claude `MessageDisplay`, initial `Stop` | `.agents/hooks/question-research.sh` | Check the [five fields and source read](docs/timed-confirmations.md#research-before-asking). Verify three choices with pros, cons and one recommendation before tool use or at Stop for prose. Claude filters individual question lines. |
| Claude `AskUserQuestion` after research and at `PostToolUse` | `.agents/hooks/pr-review-question.sh` | Bind the exact [local review question](docs/timed-confirmations.md#local-pr-review) only after research passes. Record one timely choice. A launcher card first ends its ordinary-question deadline. |
| Human prompt; Claude card `PostToolUse` | `.agents/hooks/ordinary-question.sh` | Called by the prompt and card hooks. A human reply or card answer ends an [ordinary-question deadline](docs/timed-confirmations.md#ordinary-questions); an unanswered card timeout applies it. |
| Typed design decision | `.agents/hooks/design-decision-prompt.sh` | Record a reply bound to the current request and session. |
| Retry after a missed Desktop choice | `.agents/hooks/preflight-design-doc.sh` | The [design transaction](docs/timed-confirmations.md#missed-desktop-redesign) can recover an explicit Redesign from the issuing session. A fresh audit and advice remain required. |
| Typed ledger dismissal | `.agents/hooks/ledger-dismiss-prompt.sh` | Record a human's dismissal of one open ledger finding on the current branch. |
| Opt-in `UserPromptSubmit` | `.agents/hooks/rule-recency.sh` | Reference workflow and writing skill; absent from plugin manifests. |
| `SubagentStart`, `SubagentStop` | `.agents/hooks/auditor-control.sh` | Track workers, escalation, completion, overrides, and Git attempt closure. |
| Auditor/advisor start, tool, stop | `.agents/hooks/audit-deadline.sh` | Publish native dossier-worker ownership, enforce deadlines, and clean up owned tasks. |
| Design auditor/advisor tools | `.agents/hooks/audit-privacy.sh` | Reject recognizable personal identifiers and key requests; see [privacy limits](docs/design-and-pr-gates.md#audit-rule-ownership). |
| Exact design-run Bash action | `.agents/hooks/preflight-design-worker.sh` | [Launch the assigned reviewer](docs/design-and-pr-gates.md#result-ownership) automatically. Own the broker, bounded collection and publication within 10,120 seconds. |
| Editor, notebook, patch `PreToolUse` | `.agents/hooks/preflight-design-doc.sh` | Check [each managed target worktree](docs/design-and-pr-gates.md#editor-scope). Skip unmanaged repositories, outside paths and exact assigned auditor reports. |
| Commit/push `PreToolUse` | `.agents/hooks/preflight-commit-push.sh` | Delegate to installed Git gates; deny with an explicit next action. A leftover `.claude/.last-audit*.json` blocks agent commits and pushes; the denial names the `rm` command. |
| GitHub/PR shell `PreToolUse` | `.agents/hooks/preflight-pr-review.sh` | Check writing, privacy, design, description, size, and human review acknowledgment. |
| PR body file | `scripts/gh-pr.sh` | Run the same PR checks and publish the checked snapshot over stdin. |
| Issue, comment, review, and release text file | `scripts/gh-write.sh` | Apply GitHub writing checks to a bounded snapshot and pass it over stdin. |
| Remote-write `PostToolUse` | `.agents/hooks/post-remote-write-watch.sh` | Attach successful writes to PR monitoring; after a push, ask for a draft PR on a feature branch without one. |
| Push `PostToolUse` | `.agents/hooks/post-push-ledger-file.sh` | File unfiled ledger entries for the pushed branch as issues; never block. |
| Test `PostToolUse`; Claude failure event | `.agents/hooks/record-test-run.sh` | Record supported completed `make test...` results in ignored test-run receipts. |
| `Stop` | `.agents/hooks/stop-gate.sh` | Check questions, [prose](docs/writing-checks.md#mandatory-summary) and open findings. A single JSON object skips only the question and writing checks. Continue timed requests, remind once about audited work left uncommitted or unpushed, then execute verdict checking. A payload without a non-empty `session_id` blocks. |
| Claude `StopFailure` | `.agents/hooks/record-api-failure.sh` | Record failure kind for `scripts/resume-on-network-error.sh`. |
| Claude async `StopFailure` | `.agents/hooks/resume-after-api-failure.sh` | Resume eligible interactive failures at most three times per session in ten minutes. |

## Subsystem references

| Need | Reference |
| --- | --- |
| Understand design and PR decisions | [Design and PR gates](docs/design-and-pr-gates.md) |
| Trace a commit or push | [Git hooks](.githooks/README.md#git-gates) and [audit routes](.agents/hooks/audit/architecture.md#audit-producers) |
| Diagnose a blocked final reply | [Stop gate decisions](.agents/hooks/audit/architecture.md#stop-gate-decisions) and [audit state](.agents/hooks/audit/state.md#state-files) |
| Check response authority or writing limits | [Timed confirmations](docs/timed-confirmations.md) and [writing checks](docs/writing-checks.md) |
| Inspect PR watch delivery | [Watcher lifecycle](.agents/watch/consumer-lifecycle.md#producer-and-delivery-contracts) |
| Maintain installation or check API changes | [Installation runtime](scripts/README.md#installation-runtime) and [API compatibility](scripts/api-compatibility.md#api-compatibility) |
| Recover approved Codex hooks | The [bootstrap](scripts/codex-plugin-bootstrap.sh) verifies an enabled upgrade. The [optional helper](scripts/codex-hook-reload.py) compares fresh hook metadata with saved approvals before requesting a user settings reload on the local daemon. |

### Remote write checkout

The PR watcher resolves the branch, origin and event log from the directory where the shell tool ran.
For example, opening a PR from checkout B uses B’s journal even when the hook starts in checkout A.

The [directory parser](.agents/lib/hook-host.sh) uses the first non-null field in `tool_input.workdir`, `tool_input.cwd` and `cwd`.
If all three are absent or null, the hook uses its working directory.
An invalid field, inaccessible directory or path outside a Git worktree stops attachment.

The tool directory, Git root and journal directory must each fit on one line.
The hook skips multiline paths because shell command substitution can strip a trailing newline and select a different checkout.

### Commit/push attempts

Both [Git review routes](.agents/hooks/audit/architecture.md#commitpush-attempts) apply the [shared criteria](.agents/prompts/audit/commit-push-criteria.md#investigate) to the staged or outgoing changes.
The auditor must verify [exact design conformance](docs/design-and-pr-gates.md#design-conformance) before it can pass the implementation.

Reviewers reject one-off investigations and comparison files. A screenshot used by a regression test can stay, while a PR comparison belongs outside the checkout.

PreToolUse reads `tool_input.command` or `tool_input.cmd` and checks the first matching Git operation in the current worktree.
The [shell scanner](.agents/lib/shell-scan.sh) inspects prefixes, chains, substitutions and shell heredocs without executing them.
It records unquoted redirection positions and keeps process substitutions inside their words.

For example, printing `"<<EOF"` leaves subsequent commands visible to the scanner.
The hook binds the complete `env FILES='a b' git commit -m 'fix: update files'` command, including the quoted file list.

| Input | Audit behavior |
| --- | --- |
| Leading assignments or `env` with assignments | Empty values, quoted spaces, escapes and substitutions stay inside the assignment. |
| `env -iu TMPDIR release.version=1 git commit` | Consume the unset operand and accept environment names that contain dots. |
| Marker assignment, `env` with ignore-environment or unset options, or Git inside an executable heredoc | Require [launcher ownership](.githooks/README.md#git-gates) even if the host hook sees a marker. |
| Commit | Save the command hash and up to 8,192 bytes of text. Oversized commands retain only the hash. |
| Push | Save the command hash and session context. Git supplies the outgoing refs to pre-push. |

This requires a delivered shell event. Git global options, wrapper directory changes, computed commands and `env -S` are outside this matcher’s contract.

See [attempt ownership and next actions](.agents/hooks/audit/architecture.md#commitpush-attempts).

### Timed subagents

See [auditor deadlines and recording windows](.agents/hooks/audit/architecture.md#timed-subagents).

Stop retries retain the [original request and tool evidence](.agents/hooks/audit/architecture.md#final-turn-bookkeeping-reader)
across host-marked feedback. For verdicts with unread transcript coverage or blocked proof,
validation and recording require verified finding evidence matching each new finding.
Replaying a recorded decision preserves its original outcome.

### Audit progress

Design, Git and final-response auditors record new high, low and nit issues in `advisories`.
Only critical issues open blocking findings. A mixed report retains its notes and retries the blockers.

For example, a high performance concern alone permits PASS. A confirmed unsafe bypass alongside it requires FAIL.
The [audit record](.agents/hooks/audit/state.md#progress-diagnostics) keeps earlier open blockers until review resolves them or a recovery decision applies.

History inspection for commit, push, and verdict, plus design status, uses `.agents/lib/audit-loop.jq` for read-only classification.
For example, two ERROR rounds report `infra` while the existing reflection and permission checks still apply.
See [progress diagnostics](.agents/hooks/audit/state.md#progress-diagnostics) for severity, legacy records, bounds, and reconstruction limits.

The design gate stores recovery reservations in its audit record under the existing clone-wide transaction.
One fresh owned referee can recheck repeated high findings; its evidence changes an overlay without replacing the ordinary FAIL.
One Shrink reservation captures the original design and findings before requesting a local draft, followed by publication and complete ordinary review.

See [design recovery ownership](.agents/hooks/audit/state.md#design-recovery-ownership) for bindings, interruption, and authority boundaries.

## Follow-up capture

The optional Claude launcher injects the queue rule and handle through SessionStart. The SDK binds queue calls to the native root, prompt, and Git common directory. A PreToolUse callback inserts a one-use permit after checking that binding.

The capture callback waits for the installed Stop gate to allow the turn. It can ask once per prompt for an exact draft acknowledgment, including an empty set. A later tool call or model turn invalidates the seal.

- The operator stores clone-keyed SQLite state outside the checkout, beyond the agent account's access.
- An operator-owned registry binds each clone to one journal across linked worktrees and same-filesystem renames.
- Finished drafts leave the active queue and keep deduplication records; status and history read at most 50 completed records per page.

The queue lock covers archive writes. A journal in an unsupported format fails closed and names the re-initialization steps.

The operator checks the private SDK installation before loading any of its code. Startup reclaims abandoned handles when their recorded owner process has exited. The active draft size limit leaves room for approvals, close evidence, and retry state.

- The qualified macOS one-shot launcher requires an allowed final Stop, a completed root result, SDK stream exhaustion, and clean child exit.
- If Claude omits SessionEnd, the launcher records the close after observing those signals.
- The root result starts one deadline for SDK exhaustion and child closure; a timeout forces teardown and holds the drafts.

Enrollment pins a GitHub repository ID. The operator grants public disclosure for the exact revision and destination, including the embedded marker. A clone lock spans the durable attempt and the single create request.

- After an ambiguous create, drains search the original repository's open and closed issues for the recorded author and marker; unmatched sweeps never create again.
- Drains resume after the last serviced draft and reduce oversized pages at the same cursor.
- Each drain allows 30 seconds, 10 requests, and up to five seconds per request.

## Boundaries

Local gates are workflow checks; unsupported routes and writable state prevent sandbox/server-policy guarantees.

| Boundary | Contract |
| --- | --- |
| Host to hook | `BOXLITE_HOOK_HOST` declares routing only. Claude prefers `CLAUDE_PLUGIN_ROOT`, Codex and generic prefer `PLUGIN_ROOT`, and both fall back to the alternate root. Session markers do not route. Codex may export both aliases. Generic identity stays unknown; the OMP bridge exports `omp`, which routes as unknown. |
| Hook to agent | Dossier audits use parent dispatch through `.agents/lib/subagent.sh`; the fixed design action launches fresh CLI workers inside the host hook. |
| Audit task | [Role contracts](.agents/lib/audit-task.jq) check final inputs and derive model-visible declarations. [Evidence selection](docs/design-and-pr-gates.md#audit-task-inputs) binds Shrink comparisons to exact candidates. |
| Agent to auditor | Dossier auditors write their reports; design workers return JSON on an owned channel. Gates validate publication without authoring judgments. |

### Gate to state

| Artifact | Binding / mismatch behavior |
| --- | --- |
| Turn dossier | Branch, HEAD, tree, generation, session, epoch; stale/mismatched evidence discards into fresh detection. |
| Commit/push dossier | Branch, HEAD, staged/pushed diff, command, and commit subject. OpenAPI evidence also binds the comparison base and candidate. Mismatches and age beyond five hours deny. |
| Receipt | Match one commit by parent, tree, subject and API base. A session handoff also requires a current prompt and clear push history. |
| Design verdict | Root, branch, URL, live-content SHA-256; automatic results require worker provenance and advice bound to the verdict task. Human overrules retain their content binding. |
| Review inputs | [Assigned design and Git reviewers](docs/design-and-pr-gates.md#audit-rule-ownership) receive task evidence automatically. Anonymous issue matching controls the research cache. |
| Timed PR review | Bindings survive explicit renewal; archive the prior attempt before publishing a fresh pending ID and deadline. Renewal grants no approval. |

## Invariants

| Authority | Invariant / owner |
| --- | --- |
| Verdict | Gates never author verdicts; consumed PASS/advisories stay out of model input; advisories reach humans only. |
| Turn | Never judge a message twice; stale/parked evidence cannot approve later claims; incomplete refresh cannot erase failure. |
| Design | Linked worktrees share an installation. Each managed target needs its own live PASS plus advice or a human overrule. Only authenticated reply routes record choices. |
| Git | Humans remain exempt; receipts bind parent/tree; session/plugin version disagreement requires reload. |
| Retry | Timeouts permit reflected review, never approval; preserve failed cycles and candidate-bound execution proof. |
| Override | `.agents/lib/auditor-override-state.sh` records `OVERRIDDEN BY USER`, never PASS, prompt-scoped and ≤1 hour. |
| Host/config | Closed Codex event set; declared host/root precedence; invalid hold denies; `.agents/state/` stays ignored. |

The [result ownership contract](docs/design-and-pr-gates.md#result-ownership) binds fresh design workers to exact snapshots and serializes their results with human decisions.
Generation and recording share [design result limits](docs/design-and-pr-gates.md#design-result-limits); host schemas expose supported constraints, and recorders reject invalid fields before publication.

## Glossary

- **dossier**: auditor's bound JSON verdict.
- **generation**: audit request identity; revised claims require a fresh one.
- **session scope**: suffix separating sessions sharing a checkout.
- **prompt epoch**: counter revoking old authority on real user input.
- **rung**: logged Stop decision stage.
- **triage**: model/regex decision whether claims need proof.
- **marker**: a host or session signal. A local PR approval lives in the review request.

### Authorization terms

- **receipt**: parent/tree/subject-bound commit approval spent by push.
- **override**: prompt-scoped bypass recorded as user override.
- **revoke**: invalidate older prompt authority.
- **parked**: failed dossier retained for fresh review.
- **stale**: binding/age mismatch; discard turn evidence, deny Git approval.
- **blind-allow**: finish unjudged when transcript lacks assistant text.

### Installation and watcher terms

- **hold**: full lowercase SHA freezing adoption.
- **tooling.ref**: configured floating source; current records adopted revision.
- **guidance block**: hash-marked workflow; missing/edited denies, behind warns.
- **twins**: normalized Claude/Codex manifests; generic shares Codex events with unknown identity.
- **watch**: one post-push JSON event stream/run ID.
- **wake**: async host turn authenticated by an unspent nonce.
- **author review acknowledgment**: a fresh, unedited head SHA comment from the human author or an [eligible organization member](docs/design-and-pr-gates.md#author-review-acknowledgment). The [publisher](.agents/lib/pr-author-review.sh) adds [reply instructions](.agents/prompts/pr/pr-author-review-reply.md) only while waiting for an eligible human.

## Code map

| Location | Owner |
| --- | --- |
| [hooks/](hooks/README.md) | Host manifests. |
| [.agents/hooks/](.agents/hooks/README.md), [audit/](.agents/hooks/audit/README.md) | Stable lifecycle hooks, shared helpers, and audit runners. |
| `.agents/lib/` | Sourced state, host, receipt, rendering, and dispatch libraries; see [shared libraries](#shared-libraries). |
| [`.agents/prompts/`](PROMPTS.md#runtime-contracts) | Runtime Markdown templates. |
| `.agents/watch/` | Producer, durable intent, pending delivery, consumers. |
| `.agents/skills/`, `.claude/agents/` | Complete skills and native auditor/advisor specs. |
| [.githooks/](.githooks/README.md), [scripts/](scripts/README.md) | Git gates and maintenance commands. |
| `guidance/workflow.md` | Consumer policy. |
| [`guidance/visuals.md`](guidance/visuals.md) | When docs, comments, and designs need a visual; design and commit-push auditors apply it. |
| [`tests/`](tests/), `tests/host-parity.test.sh`, `tests/architecture.test.sh` | Plugin suites by subsystem, asset parity, map coverage. |

Entry paths stay stable. Runtime helpers live in subsystem directories. Tests resolve implementation paths from the plugin root.

Claude/Copilot use `skills` and `agents` aliases. Host parity checks Codex's canonical paths in symlink-free cache copies.

### Design worker implementation

| Module | Responsibility |
| --- | --- |
| `.agents/hooks/design-worker-state.sh` | Private snapshot, assignment, human acceptance, and publication transitions under the clone transaction. |
| `.agents/hooks/design-worker-group.sh` | POSIX leader adapter over the shared in-group controller. |
| `scripts/design-worker.py` | Exact snapshot identities, installed profiles, canonical tasks, native result parsing, and setup/review supervisors. |
| `scripts/design-worker-broker.py` | Typed read-only source/history/cache tools over a private Git tree, isolated public prefetch, a 256 MiB current-text ceiling, and [declared result limits](docs/design-and-pr-gates.md#broker-and-lifetime). |
| `scripts/design-worker-process.py` | Separate POSIX lifetimes and suspended Windows Job Object assignment. |
| `.agents/design-worker-policy.json` | Optional CLI version and model pins; optional qualified administrative paths and provider settings. |

### Shared libraries

| Library | Used by | Owns |
| --- | --- | --- |
| `.agents/lib/tooling-profile.sh` | Installer, refresh, verification, profile validation, host bootstraps | Profile `tooling` fields and hold policy; callers report its error. |
| `.agents/lib/shell-scan.sh` | `.agents/hooks/preflight-commit-push.sh`, `.agents/hooks/preflight-pr-review.sh`, `.agents/hooks/preflight-design-worker.sh` | Splits shell source into simple commands without running it. |
| `.agents/lib/pr-watch-attachment.jq` | `.agents/hooks/post-remote-write-watch.sh`, `.agents/watch/pr-watch-attach.sh` | Pre-push attachment manifest schema. |
| `.githooks/hook-lib.sh` | Git hooks | Delegated commit/push gate call and the sync-then-chain step. |
| `.agents/lib/audit-reflection-gate.sh` | Pre-push, commit/push preflight and headless auditor | Git history uses the physical root, session, branch (`HEAD` when detached) and gate. The prompt epoch checks freshness separately. |
| `.agents/lib/commit-push-evidence.sh` | Pre-push and headless commit/push auditor | Complete-source checks and identical sanitized push rendering; see [published-main merges](.githooks/README.md#published-main-merges). |

`scripts/push-merge-evidence.py --publish` owns optional receiving-service proof, committed-tree evidence, shared sanitized rendering, and atomic endpoint replacement under one deadline and process lifetime.
Private staging shares the endpoint filesystem; rendering failure or timeout preserves the endpoint and terminates owned descendants.
The pre-push hook retains complete endpoint source through local checks; publication requires complete scoped output within both raw and sanitized limits.
The helper excludes Git's inherited helper directory from executable lookup before launching its owner, then validates the exact default within the owned deadline.
Git, curl, Bash, proof subprocesses, and sanitized rendering share the restored search path; custom or ambiguous helper selections preserve endpoint evidence.

### Skill ownership

| Skill | Owns |
| --- | --- |
| `boxlite-writing`, `boxlite-pr-preparation` | Writing policy; inspect/illustrate/write/verify PR preparation, with core tables inline. |
| `boxlite-research` | Source checks, evidence comparison and recommendations for designs and decision questions. |
| `boxlite-design-doc` | Design search requirements, bug history, research log, outline and pre-code gate. |
| [boxlite-user-interface](.agents/skills/boxlite-user-interface/SKILL.md) | API research before design and shared behavior across SDKs, local BoxLite and Cloud. Distinguish language conventions, capability limits and unverified results. |
| `boxlite-clean-code`, `google-code-review` | Coding/refactoring principles and repository-subordinate attributed review guidance. |
| `boxlite-shell-engineering` | Shell I/O, portability, state, verification; topic-indexed complete licensed references. |
| `boxlite-frontend-engineering` | Web UI design, React/TypeScript/Tailwind rules, licensed references and notes. Agents must check [UI copy](.agents/skills/boxlite-frontend-engineering/SKILL.md#ui-copy) manually during design and review. `ui-check.mjs` runs pinned axe, captures screenshots and checks focus. |
| `boxlite-reading-highlights` | Exact selection, reversible browser marks; cache requires matching live text/fingerprints/settings, never automatic replay. |
| `boxlite-distill` | Knowledge/minimal implementation scope, removal test, fidelity, execution, reader sufficiency, evidence results. |
| `boxlite-visualize` | Source-grounded `diagram.md`/`evidence.json`; render/fit/trace validation in `validation.json`, then visual inspection. |

Share whole skill directories, including references. Skill discovery adds no publication authority; [instruction owners](CONTRIBUTING.md#instruction-ownership) keep policies and checkers.
