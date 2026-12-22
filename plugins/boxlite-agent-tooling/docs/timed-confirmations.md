# Human confirmations

## TL;DR

The agent asks for local PR review with two choices. Each timed decision uses one saved request.

## Timed confirmations

`.agents/lib/user-question.sh` renders and parses questions. Host hooks check the checkout and session. The state machine validates the full request ID under its lock.

| Decision | Answer | Five-minute fallback |
| --- | --- | --- |
| PR size | `pr-size-exception: <request-id> Bypass limit` or `Split PR` | Split. |
| [PR review](#local-pr-review) | **Keep draft** or **Reviewed, proceed** | Keep draft or uncreated. |
| Design | `design-decision: <request-id> <choice> <reason>` | Keep edits blocked. A matching explicit decision can arrive later. |
| Git retry | `commit-audit-decision: <request-id> <choice>` or `push-audit-decision:` with the same arguments | Reflect again. A fresh audit is required. |

Answer in the checkout and session that opened the question.

The PR review gate rechecks the target before consuming the request. It allows one retry within 600 seconds of acceptance. Size approval never grants review authority.

Git retry matches the session, epoch, branch, head, and latest failure. A recorded **Stop** keeps Git blocked. Silence never approves.

### Local PR review

Review the diff and PR description. The agent asks once whether to proceed.

- **Keep draft** leaves the PR in draft or uncreated. This first choice grants no approval.
- **Reviewed, proceed** permits one retry for the current request. For example, selecting it for PR 42 cannot authorize PR 43.
- Draft creation skips this question. GitHub’s [author acknowledgment](../CONTRIBUTING.md#author-review-acknowledgment) remains separate.

| Host | How to answer |
| --- | --- |
| Codex with asynchronous questions | Select a choice. The prompt hook checks the returned question and answer. Sending the question grants nothing. |
| Claude with the [local launcher](#presentation-and-continuation) | Select a choice. Hooks check the exact question and tool call. Idle dismissal grants nothing. |
| Other sessions | Send the complete displayed choice in chat, including the bracketed reference. |

The reference uses the first 12 hex digits of the random request ID to distinguish questions in the same session.
A bare yes, a change summary, a stale question or an answer after the deadline grants nothing.
The local checks trust the host and installed hooks.

### Renewal

Only explicit human instruction renews an expired or declined review or size request.
Show the current diff and description before renewing review; remeasure the diff before renewing size.

For example, expired review R1 becomes pending R2; R1's late reply cannot approve R2.

```sh
bash <plugin-root>/scripts/timed-user-prompt.sh renew STATE REQUEST_ID 'VERBATIM_HUMAN_INSTRUCTION'
```

The state machine archives the old record and instruction under lock, then publishes a fresh ID and 300-second deadline. A reply to the archived ID cannot answer the new request.

Renewal preserves the target binding and grants no approval; the replacement requires a fresh timely reply.
Ordinary retries retain the pending ID and deadline; pending, accepted, and consumed requests cannot be renewed.
The publishing gate checks the current target and description before consuming acceptance.

After a write error, inspect the active request and `STATE.expired-REQUEST_ID.json` before retrying.
An archive with the original active ID means publication failed; an active ID matching `successor_id` means the replacement was published.
Keep both records intact; neither outcome grants approval, and an existing archive blocks another renewal of its original ID.

### Unsupported records

Incompatible records, including free-text PR review requests, block at the reported path and keep their bytes. To restart it, stop the affected sessions, archive only that file, and open a fresh request. An explicit Git **Stop** stays in effect until the human authorizes a fresh audit.

### Presentation and continuation

Other timed decisions use nonblocking text. `scripts/continue-timed-prompts.sh` reports pending requests and delivers expiry or split instructions once.

The local Claude launcher enables PR review and Force pass cards with a five-minute idle timeout. It disables Remote Control for that session.

```sh
bash plugins/boxlite-agent-tooling/scripts/claude-with-timed-prompts.sh
```

Interaction can reset the idle timer. The review deadline applies even if a card stays open.

Dismissing Force pass leaves the auditor running. The auditor override keeps its eligibility and expiry checks.
