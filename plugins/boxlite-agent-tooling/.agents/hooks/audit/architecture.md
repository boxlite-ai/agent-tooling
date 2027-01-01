# Audit architecture

## TL;DR

Auditors produce bound dossiers. Gates validate those dossiers against the live action before granting authority.

See [runner usage](README.md), [state files](state.md), and the [system map](../../../ARCHITECTURE.md). Paths in code spans are relative to the plugin root.

## Audit producers

| Caller | Producer | Contract |
| --- | --- | --- |
| Stop, synchronously | `.agents/hooks/audit/run-verdict-audit.sh` | Load verdict skill into the current host's model CLI; publish turn dossier. |
| Git/CI/plain shell | `.agents/hooks/audit/run-commit-push-audit.sh` | `codex exec`, private writable scratch, read-only repository/evidence, hooks/user config disabled. |
| Native agent | `.claude/agents/` specs via `.agents/lib/subagent.sh` | Parent dispatches `Task` on Claude or `collaboration.spawn_agent` on Codex. |

Headless commit reconstruction uses captured index tree; push uses verified outgoing trees; verify reconstruction before tests and recheck tree/diff/subject before publication.

- On macOS and Linux, a controller sends TERM and KILL to its own audit group, even after the leader exits.
- On these platforms, unverified cleanup blocks accepting the auditor's dossier. Stop ends its diagnostic read even when a surviving process holds stderr open.
- Scratch owns `TMPDIR`; exclude generic temp/additional write roots; network permits design retrieval.
- Scratch `bin/mktemp` adapts default invocations only; prepend after shell initialization; explicit options/templates pass through.
- `commit-push-tests.md` requires candidate-bound receipts, complete native execution records, or safe reruns; sandbox denial needs another route or unchecked finding.
- Follow continuation IDs to terminal results; wrapper completion, prior summaries, transcript paths, and current-tree inference cannot certify execution.
- [Workflow proof rules](../../../guidance/workflow.md#test) distinguish existing defects, new contracts, and mixed changes; reuse alone is not a fix, and setup/compile failures do not reproduce defects.

### Provider selection

Manifests set `BOXLITE_HOOK_HOST`, replacing inherited identity; `.agents/lib/hook-host.sh` accepts only that exported marker and otherwise reports `unknown`.

| Host | Routing |
| --- | --- |
| Known Claude/Codex | Use that provider only; explicit command overrides win. |
| Known-provider failure | Classifier falls back to regex; auditor failure blocks. |
| Generic or unmarked | `unknown`; available providers are tried Claude-first. |

`.agents/lib/codex-cli.sh` resolves `CODEX_BIN`, PATH, then desktop binary without choosing host.

- Classification runs read-only in scratch with hooks, shell tools, subagents, user config, and project instructions disabled; global instructions may load.
- Lookup and execution share bounded capture/deadline; `.agents/lib/audit-network.sh` reads trusted user proxy data, respecting inherited choices without evaluating repository/PAC text.
- `.agents/lib/audit-diagnostics.sh` retains bounded masked execution metadata/stderr; child failure overrides even a written PASS.
- Counts such as `60/60 tests passed` and `60 passed, 0 failed` trigger classification; independent evidence establishes proof.

## Timed subagents

Shared policy: `.agents/prompts/audit/deadline-policy.md`; advisor stays advice-only.

| Runtime state | Result |
| --- | --- |
| Deadline, [Git design comparison](../../../docs/design-and-pr-gates.md#design-conformance) incomplete | Critical finding and FAIL. |
| Deadline, confirmed blockers | FAIL. |
| Deadline, no blockers | PASS with advisories for unfinished checks. Only reviews without a mandatory design comparison can pass with zero checks. |
| Missing report, cancellation, crash, hard kill | Execution error; no automatic PASS. |
| Headless verdict runner's own deadline | Execution error; Stop ends the reply with a human-only "not independently verified" notice unless a FAIL, open finding, parked FAIL or truncated snapshot holds it. |
| Past deadline | Stop investigating; record and clean up owned tasks; block one record-less stop. |

`.agents/lib/subagent.sh` owns budgets, recording windows, and delivery; `.agents/lib/subagent-identity.sh` shares identity; `.agents/lib/commit-push-stop.sh` records Git stops.

| Auditor | Deadline source | Post-deadline operation |
| --- | --- | --- |
| Design/advisor | Content-bound task, default 900 seconds | `design-doc.sh verdict` / `advice`. |
| Commit/push | Attempt link, default 900 seconds | Write naming `dossier_path`; owned cleanup. |
| Native verdict | Immutable attempt initialized from live request | Bound dossier write/validation and owned cleanup. |
| Headless verdict | `VERDICT_AUDITOR_TIMEOUT`, default 180 seconds | Recording window; the runner's completion monitor stops the group at 240 seconds and exits 124; worker alarms fire 15 seconds later as a backstop. |

Matching re-entry preserves deadlines; headless recording gets `min(60, budget)` seconds within the 3540-second ceiling; startup/cleanup add elapsed time.

- Claude explicitly grants four tools with `--allowedTools` because safe/print mode supplies no hook permissions or approver.
- Stream-json sends `.agents/prompts/subagent/timed-subagent.md` once at expiry, interrupts after 30 seconds only if undelivered, then stops at record-window expiry.
- Default: record 180s, interrupt 210s, stop 240s; delivered messages are never resent/interrupted; incomplete records deny; Win32 Perl lacks this record turn.
- Codex/custom commands receive absolute deadline/policy initially; Codex accepts no later input; tool-matcher tests exclude hosted-search bypasses.

### Native verdict initialization

`.agents/lib/verdict-audit-task.sh` initializes synchronously at start, with idempotent tool fallback requiring matching task/control ownership.

- Validate request, generation, epoch, Git binding; store host identity separately and link immutable history/dossier.
- Missing/revoked requests grant no deadline; old events cannot take over replacement tasks; cleanup compares ownership records.
- Stop records a valid result or ERROR; parent-consumed results survive cleanup/replay.

## Commit/push attempts

| Phase | Owner / behavior |
| --- | --- |
| Prepare | Preflight binds attempt/history; cancels differently bound open work; writes scoped task link with deadline and empty host identity. |
| Start | `SubagentStart` binds worker generation under control lock. |
| Stop | Matching worker records once; old events cannot close replacements. |
| Resume | Block once for missing dossier or pre-deadline `high: unchecked:`; otherwise record dossier/ERROR. |
| Handoff | Headless cancels/prepares its own attempt only after checking unfinished same-scope workers. |

Native auditors do not prepare/record history themselves; deadline hooks enforce timing rather than prompt-only timers.

Every Git denial includes next action, owner, step, and completion condition in `permissionDecisionReason`.

The audit task and a FAIL's findings travel by claim check ([design #407](https://github.com/boxlite-ai/agent-tooling/issues/407)), keeping the reason under its 8,192-byte cap:

| Part | Behavior |
| --- | --- |
| Store | `.agents/lib/audit-task-file.sh` writes `.agents/state/audit-tasks/<sha256>.md` (mode 600) per request, refreshing its age; prunes files older than 5 hours; needs no session or attempt. |
| Pointer | The reason carries `AUDIT_TASK_FILE_JSON` (path, SHA-256, size) and a `scripts/read-audit-task.sh` command. |
| Read | The script prints only a regular, non-symlinked file of that exact size and hash; otherwise the auditor writes no dossier. |
| FAIL | The reason gives finding/advisory counts and the saved copy's path, since a relaunch replaces `last-audit.json`; the headless runner builds its own prompt. |

| Action | Parent responsibility |
| --- | --- |
| `audit` | Launch bound review, then retry; unchanged FAIL needs no cosmetic change/new receipt. A stalled loop receives one [referee task](../../../docs/design-and-pr-gates.md#commit-and-push-referee) in place of a review. |
| `recover` | Repair prerequisite and verify; unscoped FAIL returns through a real session-bound route. |
| `reflect` | Run discriminating check, submit validated reflection, retry. |
| `wait` | Finish worker/choice or repair unverifiable state; preserve history/links/timers. |
| `stop` | End retry chain; no prepare, launch, or history reset. |

- `audit-reflection.sh next-action` returns locked structured outcomes.
- `inspect-scope` distinguishes prepared/active/pending-stop/unresolved ownership; preflight/headless check exclusion before replacement and launch.
- Allow one local reselection; persistent conflicts need intervention; consumed PASS never returns; changed candidates require new invocation.
- Native admission relies on a cooperative parent; arbitrary independent Agent calls are outside it.

## Commit/push review criteria

Both routes load [shared criteria](../../../.agents/prompts/audit/commit-push-criteria.md); missing/invalid delivery blocks dispatch; operation inputs remain untrusted.

- Apply scoped rules/design first; investigate bugs, performance, and maintainability by risk; verify findings and reconcile complete coverage even after blockers.
- Critical/high findings FAIL; low/nit stay advisory; deadline policy governs unfinished proof; entries require anchors and pass conditions within 1024 bytes.
- `google-code-review` loads attributed, pinned CC BY 3.0 guidance beneath repository contracts; Claude defaults to high effort, Codex retains its default.

Prompt tests establish delivery, not model compliance or recall.

## Evidence

### Auditor transcript

`boxlite-verdict-audit` owns discovery/proof/output; thin native specs and all runner routes load it explicitly; missing skill/discovery guide denies.

- Supply `parent_session_id`, `parent_host`, `audit_started_at`, repository/dossier binding; no transcript path or claim JSON required.
- Verify parent/repository/turn, then review only the selected turn. Look up older records for identity, specific claims, or required retry checks.
- File proof rechecks identity and the digests of used ranges. API proof rechecks complete ordered records and their content or immutable version.
- Native snapshots with a user boundary supply exact byte ranges to the auditor. A consumed PASS attempts to persist the session's last index as a discovery hint.
- Confirmed identity failures block. Keep tracing unfinished claims until the runtime deadline.
  Native records use ≤64 KiB outputs without a cumulative read cap.

### Final-turn bookkeeping reader

`.agents/lib/verdict-audit-state.sh` decodes from transcript end to last real user message, at most 64 MiB, with a 15-second alarm.

The reader checks [host attribution](../../skills/boxlite-verdict-audit/references/transcripts.md#fix-the-stop-audit-boundary) on native user messages. A retry keeps the original request, tool results and every assistant revision in the same byte range.

| User-role text encountered while scanning backward | Action |
| --- | --- |
| All blocks attributed to a command hook | Continue to the preceding record |
| User pastes the same hook prompt | Start the range at the pasted message |
| Missing, mixed or malformed attribution | Keep the user boundary |

Earlier history contributes only `source_sha256`; runner keeps/cleans a private bounded snapshot, with `-` meaning explicitly incomplete; bookkeeping never substitutes execution proof.

Stop uses two selections from this reader.

- Without a supplied reply, the summary reads the latest assistant message since the last request or attributed feedback. Its 256 KiB limit covers only the encoded reply. Earlier claims can still overflow the audit budget.
- Verdict preflight retains the whole user turn. On a retry, it compares the latest reply after feedback with the supplied text. Commentary counts as evidence but cannot confirm a final reply.

For the verdict checksum, preflight joins text blocks within one message without a separator.
For example, `["All ", "tests pass."]` matches the supplied reply `All tests pass.` and keeps its checksum.
Separate assistant messages stay in order with a blank line between them.

If the texts differ or the reply is missing, preflight refreshes up to ten times at 200 ms intervals.
Each refresh and audit re-entry checks the length and digest of the previously captured bytes.
The host can append records, but a shorter or rewritten transcript leaves the evidence incomplete.

| Result | Audit evidence |
| --- | --- |
| Matching append | The native turn contains the reply once. |
| Refresh cannot publish a snapshot or its failure marker | Skip the old snapshot and retry. If the final attempt fails, Stop blocks. |
| Only Stop has the retry | The last valid capture includes an assistant record with `source: "stop_payload"`. Its text counts toward the checksum and byte budget. The file hash covers only native bytes, so the snapshot omits `native_range`. |
| Neither source has the retry, or claims exceed the budget | Evidence stays incomplete. An earlier judgment cannot release the retry. |

If the [auditor](../../skills/boxlite-verdict-audit/references/transcripts.md#incomplete-bookkeeping) reports only `native_reply_pending`, a matching native append triggers one more audit of the same request.
Stop verifies the original bytes and the end of the whole turn. If the transcript grows during that check, the next Stop checks the new end.

Reply matching and the retry use the same bounded capture. Stop passes it on stdin with the prior attempt ID, so another Stop can replace the session file without changing the retry.

### Publishing a replacement verdict

The current failure blocks until history accepts the replacement.

The runner takes the exclusive audit lock and the publication lock.
Before inspecting a dossier, Stop takes the decision lock and tries to share the audit lock. Contention blocks that Stop.

```mermaid
sequenceDiagram
    participant R as Runner
    participant S as Concurrent Stop
    participant H as History
    R->>H: Start retry under exclusive lock
    S->>R: Try shared lock
    R-->>S: Busy, keep blocking
    R->>R: Exchange staged verdict and retained failure
    alt History accepts replacement
        R->>H: Record verified verdict
        R-->>S: Release lock, verdict available
    else Runner dies before recording
        S->>H: Check pending retry after lock release
        S->>S: Recover matching failure from stage
        S->>H: Record error, keep finding open
    end
```

An execution error before exchange leaves the failure in place. If history rejects a decision, the runner removes only its provisional verdict.

Rollback restores the displaced file without overwriting a newer verdict. The previous failure in history blocks Stop even while the stable path is empty.

An interrupted retry can restore only the last matching failure. A competing result or unverifiable file blocks recovery.

### Bookkeeping snapshot selection

After preview reduction, binary search retains the largest earliest-tool prefix fitting the cap, final LF included; claims stay whole or use existing fallback.

Monotonic fixed-preview growth supports logarithmic selection; byte/UTF-8 behavior remains unchanged; [checks/benchmark](../../../tests/snapshot_selection/README.md) cover the assumption.

### Stop gate to verdict check

A [single JSON object](../../../docs/writing-checks.md#mandatory-summary) skips the summary, structure and question checks. Open findings, confirmations and pending work still apply.

The Stop hook executes `.agents/hooks/audit/preflight-verdict-check.sh` with the unchanged payload, preserving output, status and signals. Missing dependencies block the hook.

## Incomplete evidence

Failed/empty refresh preserves the failed snapshot; re-entry validates it before consuming evidence, so source loss cannot become `empty-allow`.

Initially absent/empty transcripts still contain nothing to judge.

## Test-run receipts

| Host result | Receipt |
| --- | --- |
| Direct signed 32-bit integral `exit_code` | Zero PASS, nonzero FAIL; explicit interruption records interrupted. |
| Non-null process/session ID | Pending, even with exit code; no completion receipt. |
| Claude successful result without code | Recognized string stdout/stderr and optional boolean interrupted/isImage; failure event handled separately. |
| Unknown envelope/fields, invalid code, background/output-only | No receipt; printed JSON/status cannot establish completion. |

Some native Codex output lacks exit metadata and stays unobserved; recorder remains silent with working-tree-bound receipts.

## Wake and auditor lifecycle

`.agents/lib/hook-wake.sh` accepts internal wakes only once; spent/copied wakes or extra human text rotate normal prompt authority.

- Interactive API resumes record budget before announcement; only async exit 2 wakes, at most three/session in ten minutes.
- Auditor wakes last 300 seconds after escalation or stop; foreground delivery may wait for stop.
- Closed escalations survive 3660 seconds for late stops; later session prompts retire them after expiry within the three-second lock.
- Claude completion gets two credits for 300 seconds (`agent-message` and `task-notification`), or one after a pre-stop hand-back.
- Claude Bash completions preserve the epoch when the [native module](../../../hooks/claude-prompt-origin.mjs) verifies their origin. A spent dispatch tag may appear in the synthetic transcript and model input.
- If the host skips the module or its classic callback, the shell hook revokes on Bash notices. A pasted notice also revokes.
- Replays, uncredited senders, and column-zero frame lines count as real prompts; prompt cancellation never signals workspace-selected PIDs.

## Stop gate decisions

After timed confirmations and writing checks, `.agents/hooks/audit/preflight-verdict-check.sh` logs these rung/outcome pairs. `tests/architecture.test.sh` checks exact coverage.
Every record is session-scoped: a Stop payload without a non-empty string `session_id` blocks before any rung, with a reason naming the field.

| Rung | Outcome | Condition |
| --- | --- | --- |
| override | overridden-allow | Valid prompt-scoped user grant; log use. |
| history | exhausted-stop | Failure/attempt/capacity exhaustion; INCOMPLETE, no model launch. |
| extract | truncated-block | Unreadable/oversized final turn; independent FAIL required. |
| extract | blind-allow | Transcript exists, no assistant text after two seconds; unjudged. |
| extract | empty-allow | Initially absent/empty transcript. |
| cancellation | discard-generation | New prompt revoked generation. |
| dossier | discard-generation | Dossier generation differs. |
| dossier | discard-stale | Branch/HEAD/tree/age differs; fresh triage. |
| dossier | PASS-allow | Consume fresh matching PASS; human-only advisories. |
| dossier | discard-revoked | Consumption loses to revocation/replacement. |
| dossier | IN_PROGRESS-allow | Parent pauses/asks user; note deferred proof. |
| dossier | FAIL-block | Unchanged text retains the FAIL unless the sole missing native reply arrives. |
| audit | inflight-allow | No dossier, no outstanding failure for this generation, and a live runner with a deadline and start token. The next Stop checks its result. |
| race | stale-allow | Message already judged. |
| harness | noise-allow | Only harness/API-error text. |
| assertion | match-block | Whole-line completion/initial confirmation; audit without classifier. |
| runner | ERROR-block | Runner incomplete; safe metadata/diagnostic path. |
| runner | TIMEOUT-allow | Runner exit 124: own deadline, verified teardown, ERROR recorded; no FAIL, open finding, parked FAIL or truncated snapshot; human-only notice. |
| runner | TIMEOUT-reuse | Same reply and prompt epoch as a TIMEOUT-allow; same notice, no new audit. |
| triage | oversized-block | Classifier cap exceeded; file-backed audit. |
| triage | NO-allow | Model finds no trust-dependent conclusion; announce. |
| triage | YES-block | Model finds conclusion requiring proof; synchronous audit. |
| regex | none-allow | No classifier, no fallback match. |
| regex | match-block | No classifier, fallback assertion matched. |

Turn dossiers carry branch/HEAD/tree/generation, PASS/FAIL/IN_PROGRESS, findings, and optional advisories; Git dossiers use PASS/FAIL with required advisories, FAIL iff findings.
