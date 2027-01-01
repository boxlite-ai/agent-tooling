## TL;DR

These manifests connect Claude Code and Codex lifecycle events to the shared hook scripts; [omp-bridge.mjs](omp-bridge.mjs) does the same for OMP sessions.

## Manifests

| File | Loaded by | Host marker | Host differences |
| --- | --- | --- | --- |
| [hooks.json](hooks.json) | Claude Code convention | `claude` | Uses `asyncRewake`, adds `MessageDisplay`, `StopFailure` and `PostToolUseFailure`, and loads the prompt-origin module. |
| [codex-hooks.json](codex-hooks.json) | Codex plugin manifest | `codex` | Uses `async`; omits Claude-only events. |
| [generic-hooks.json](generic-hooks.json) | Generic `plugin.json` | `unknown` | Same events as Codex. |
| [omp-bridge.mjs](omp-bridge.mjs) | OMP `package.json` `omp.extensions` | `omp` (routes as unknown) | Maps OMP events onto the generic routes; spawns hooks itself because OMP passes hooks no stdin. |
| [claude-prompt-origin.mjs](claude-prompt-origin.mjs) | `modules` in `hooks.json` | — | Marks a host background-command notification as verified for `UserPromptSubmit` hooks. |

Every command exports `BOXLITE_HOOK_HOST`, the only host signal hooks read; without it the host is `unknown`.
Claude commands resolve the plugin directory through `${CLAUDE_PLUGIN_ROOT:-${PLUGIN_ROOT}}`, the others through `${PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT}}`.
Implementations live in [`.agents/hooks/`](../.agents/hooks/README.md);
[Git hooks](../.githooks/README.md) are installed separately.

## Session research reminder

The enabled plugin adds a [short research reminder](../.agents/prompts/reminders/session-research.md) to fresh sessions, including outside managed repositories.
It covers any question or decision, technical or not, whose answer depends on facts or practices the agent has not verified.

For example, an agent recommending a library migration should check current upstream guidance against the installed version. Advice on making team channels private should check how other teams do it. A spelling correction calls for no extra search.

| Host | Trigger | Delivery |
| --- | --- | --- |
| Claude Code and Codex | `SessionStart` | `hookSpecificOutput.additionalContext` |
| Copilot CLI | `SessionStart` | Top-level `additionalContext` |
| OMP | `session_start` or a new `session_switch` | Hidden `nextTurn` message in the main session |

The [reader](../.agents/hooks/session-research.sh) accepts `startup`, `new` and `clear`. Resume, fork and compaction events add nothing.
OMP skips branches with conversation history or an existing reminder.

The hook reads local files with a three-second timeout and never starts a model turn.
Missing text, disabled hooks or pending trust can leave the reminder absent. Existing design and question checks still apply.

## OMP host

[omp-bridge.mjs](omp-bridge.mjs) is an OMP extension module, loaded through the
plugin `package.json` (`omp.extensions`) and rebound in every session. It maps
OMP events onto the generic routes (`before_agent_start` →
`cancel-verdict-audit.sh`; `tool_call` → the generic PreToolUse fan-out;
`tool_result` bash → the post routes with a synthesized `tool_response`;
`session_stop` → `stop-gate.sh`) and runs the same scripts with
`BOXLITE_HOOK_HOST=omp`, which routes as unknown.

Prerequisites and limits:

- OMP 18.21 or newer; link the plugin with `omp plugin link
  <adopted-plugin-dir>` and relink after each adoption refresh.
- Verdict evidence is the final reply only. The gate's transcript parser cannot
  read OMP session JSONL, and `VERDICT_EXTRACTOR_CMD` requires OS process
  containment that many Linux hosts restrict, so the bridge sends no transcript
  path; the gate judges the payload reply. An assistant reply without text
  blind-allows, the gate's own rule for transcripts lacking assistant text.
- Verdict and commit/push audits still need the `claude` or `codex` CLI; the
  claim classifier falls back to regex without one. Without an auditor CLI, a
  reply carrying verifiable claims (completion, fixes, passing tests) blocks at
  Stop and loops — fail-closed by design; short claim-free replies settle.
- OMP caps a `session_stop` handler at 30 seconds, so the bridge enforces its
  own budget (`BOXLITE_OMP_STOP_TIMEOUT_MS`, default 25000) and maps an overrun
  to an explicit block: an over-long verdict check fails closed.
- Unwired: `SubagentStart`/`SubagentStop` native-auditor ownership,
  `StopFailure` recovery, `asyncRewake`, and refusing a prompt from
  `before_agent_start` (OMP cannot; the gate reply arrives as a displayed
  message).

## How it works

Active auditors' exact task-bound report writes bypass the design check; their deadline and lifecycle hooks still run.

The deadline Start callback publishes ownership synchronously through `auditor-control.sh publish-start`.
The asynchronous `monitor-start` callback monitors that record and cannot reopen it after Stop.

Other editor or patch calls targeting repository files follow this path:

```mermaid
flowchart LR
    edit["Repository edit"]
    route["Match PreToolUse<br/>in the host manifest"]
    gate["preflight-design-doc.sh"]
    valid{"Every managed target<br/>has design approval?"}
    allow["Continue edit"]
    deny["Identify the blocked worktree<br/>and recovery steps"]
    edit dispatch@-->|"Tool call"| route
    route invoke@-->|"JSON on stdin"| gate
    gate check@-->|"Resolve owners and check installations"| valid
    valid accept@-->|"Yes"| allow
    valid reject@-->|"No"| deny
```

The host resolves the plugin root and interprets the hook's result. Shell hooks
inspect their own command text, because a `Bash` matcher alone does not
distinguish `git commit` from an unrelated command.

## Event routing

| Event / matcher | Scripts in manifest order |
| --- | --- |
| `UserPromptSubmit` | [cancel-verdict-audit.sh](../.agents/hooks/cancel-verdict-audit.sh), which runs [ordinary-question.sh](../.agents/hooks/ordinary-question.sh) for human replies |
| `PreToolUse` / `AskUserQuestion`, `request_user_input`, `request_user_input_async` | [question-research.sh](../.agents/hooks/question-research.sh) checks the entire batch before display. |
| `MessageDisplay` (Claude) | [question-research.sh](../.agents/hooks/question-research.sh) replaces unsupported question lines. [Stop coverage](../docs/timed-confirmations.md#research-before-asking) differs from display filtering. |
| `SubagentStart`, `SubagentStop` | [auditor-control.sh](../.agents/hooks/auditor-control.sh) |
| `SubagentStart`, `SubagentStop`; `PreToolUse` / `Read`, `Bash`, `Write`, `WebFetch`, `WebSearch`, `apply_patch`, `TaskStop` | [audit-deadline.sh](../.agents/hooks/audit-deadline.sh): the design and commit/push auditors’ and the design advisor’s deadline |
| `PreToolUse` / `Read`, `Bash`, `Write`, `WebFetch`, `WebSearch`, `apply_patch`, `TaskStop` | [audit-privacy.sh](../.agents/hooks/audit-privacy.sh): no personal identifiers or key requests in design auditor and advisor probes |
| `PreToolUse` / editor or patch tools | [preflight-design-doc.sh](../.agents/hooks/preflight-design-doc.sh) |
| `PreToolUse` / `Bash` | [preflight-commit-push.sh](../.agents/hooks/preflight-commit-push.sh), [preflight-pr-review.sh](../.agents/hooks/preflight-pr-review.sh) |
| `AskUserQuestion` (Claude) | After research passes, [pr-review-question.sh](../.agents/hooks/pr-review-question.sh) binds the call to a pending PR review. `PostToolUse` checks its answer and first ends an ordinary card’s deadline. |
| `PostToolUse` / `Bash` | [post-remote-write-watch.sh](../.agents/hooks/post-remote-write-watch.sh), [record-test-run.sh](../.agents/hooks/record-test-run.sh) |
| `PostToolUseFailure` / `Bash` (Claude) | [record-test-run.sh](../.agents/hooks/record-test-run.sh) |
| `Stop` | [stop-gate.sh](../.agents/hooks/stop-gate.sh) |
| `StopFailure` (Claude) | [record-api-failure.sh](../.agents/hooks/record-api-failure.sh), [resume-after-api-failure.sh](../.agents/hooks/resume-after-api-failure.sh) |

Tool matchers select tool names; the scripts inspect commands themselves.
For example, a `Bash` call running `git commit` reaches the commit gate,
while an unrelated shell command passes through.

[rule-recency.sh](../.agents/hooks/rule-recency.sh) is opt-in through the consumer
templates; neither plugin manifest wires it. Audit runners are called by gates
or shell callers, rather than registered as lifecycle hooks.

## Validation

Run from the repository root after changing either manifest:

```sh
bash plugins/boxlite-agent-tooling/tests/host-parity.test.sh
bash plugins/boxlite-agent-tooling/tests/architecture.test.sh
```

Parity checks cover event support, command paths, host differences, and plugin
registrations. They do not prove installation or live event delivery on a host.
