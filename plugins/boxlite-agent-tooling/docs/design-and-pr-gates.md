# Design and PR gates

## TL;DR

Design and publication gates check edit authority, pull request descriptions and size, and author review.

For contributor steps, see [design registration](../CONTRIBUTING.md#pull-request-descriptions). Paths in code spans are relative to the plugin root.

## Design documents

[boxlite-design-doc](../.agents/skills/boxlite-design-doc/SKILL.md) applies [boxlite-research](../.agents/skills/boxlite-research/SKILL.md) to verify sources and compare options. Designs also require search coverage, a local log and the [design outline](../../../.github/ISSUE_TEMPLATE/design.md).

The isolated auditor and advisor receive both skills in their review tasks. The worker verifies the same files before publishing a result. Changing either skill during review invalidates that result.

`scripts/design-doc.sh` delegates provider reads and binding to `.agents/lib/design-doc.sh`.

| Record in worktree Git directory | Binding / validation |
| --- | --- |
| `agent-tooling-design-doc.json` | Canonical root, branch/detached HEAD, readable nonempty provider content, leading TL;DR under 40 words. |
| `agent-tooling-design-audit.json` | Root, branch, URL, live-content SHA-256; automatic results require worker provenance, while human overrules retain their binding. |
| `agent-tooling-design-advice.json` | Fresh advice bound to the verdict and its worker task ID, with advisor provenance; overrules need none. |
| `agent-tooling-design-worker.json` | Owned task ID, exact snapshot, review and collection deadlines, consumed or aborted status; only the owning task aborts it, and an unreadable record fails runs and the edit gate with one diagnostic naming it. |

An audit record without loop fields fails closed.

- `.agents/lib/verdict-audit-state.sh` supplies safe reads/replacement; failed reads retain no success cache.
- Notion child blocks fail closed; native block structure prevents literal text forging headings; design length has no total-word cap.
- Missing/stale authority names the auditor route; fresh PASS also waits for advice; changed content requires review again.
- Standalone `verdict` and `advice` submissions exit 2 with a diagnostic on stderr and cannot authorize edits.
- Each round checks both standards and the outline. Only critical gaps open new blocking findings.

### Advisory findings

The design record stores high, low and nit issues in `advisories`. A high issue alone allows PASS and the usual advisor review.
For example, a missing comparison example stays visible without another design revision.

An unsafe bypass in the same report causes FAIL. Only blocking findings enter `prior_findings` for the next audit.
For the same design URL, the auditor repeats each unresolved earlier finding verbatim, including an earlier high finding.

The recorder rejects a critical advisory, a new noncritical blocker or an open finding moved into advisories.
The auditor owns the verdict and must correct inconsistent reports.

### Audit task inputs

The [task contract](../.agents/lib/audit-task.jq) checks each outgoing role and supplies its field list before model launch.
The gate still verifies the result against current state. Unexpected fields cannot grant review authority.

For example, an ordinary audit after a referee sees the validated decisions.
Reopening a retracted finding requires cited new evidence.
The task keeps open findings and prefixed human overrules together, even when their combined count exceeds one result array's limit.

| Shrink state | Next ordinary review |
| --- | --- |
| Pending | Finish the reservation first. |
| No optional scope removed | Keep the consumed allowance in history. A later Redesign has no Shrink comparison. |
| Bound candidate | Compare the complete candidate with the original, even when referee decisions also apply. |
| Candidate changed before review | Restore the exact design and research log before retrying. |
| Later revision after a recorded review | Preserve history and open findings without attaching the old comparison. |

The gate reports missing or incompatible input definitions. Reload a consistent plugin installation before retrying.
A hook can verify its own files but cannot inspect a host's cached specialist by name.

### Design result limits

Generation and recording share `.agents/lib/design-result-limits.json`; `.agents/lib/design-result.jq` validates incoming arrays before publication.

| Field | Maximum items | Each item |
| --- | --- | --- |
| Auditor `findings`, `advisories` | 50 per array | 1–500 Unicode code points, without C0, DEL, or C1 controls |
| Advisor `advice` | 5 | Same string limits |

Codex receives `minLength`, `maxLength`, `maxItems`, and a control-character pattern.
Claude receives the pattern and explicit limit descriptions; its schema omits unsupported numeric bounds.
Descriptions guide generation; the recorder enforces every bound and preserves accepted strings exactly.

Advice over the length limit is the one exception to rejecting the whole result. The advice recorder drops each such item, notes it on stderr and records the rest. Findings and advisories over the limit still fail the run.

For example, a 501-character first finding fails with `findings[0]: length 501 exceeds maximum 500 characters` on stderr.
Invalid results publish no verdict or advice; the runner keeps its bounded diagnostic output without rewriting the judgment.

Both shared files join the worker's pinned inputs; edits during a review invalidate publication.
Stored audit-state predicates enforce the fixed 1–500-character/50-item audit contract; these internal limits are not configuration options.

### Research log

The research log stays out of the design, which is for human reviewers:

| Part | Behavior |
| --- | --- |
| Store | `design-doc.sh log` stores stdin (≤32,000 characters) as `{id, log}` in `agent-tooling-design-log/<sha256 of design ID>.json` under the clone's common directory (Git 2.31+). Normalized IDs (GitHub `owner/repo#N` lowercase, Linear uppercase, Notion lowercase without dashes) let URL spellings, worktrees, and re-registration share one log; removing a worktree keeps it. |
| Write | Empty input tombstones the log; records are replaced atomically, never removed, and read only as bounded regular files; a failed write keeps the stored log. |
| Hash | With no log ever stored, the bound SHA-256 is the provider body's; otherwise it hashes `agent-tooling-design-log-v1`, the body hash, and the log hash, one per line, so any log change needs a new audit in every bound worktree. |
| Show | `design-doc.sh show` renders one verified capture and appends `## Research log (local)`, the log's `sha256:` line, and the log; advice anchors resolve against that text. The log is never published; deleting the clone loses it. |
| Template | The design and [issue template](../../../.github/ISSUE_TEMPLATE/design.md) stay tool-free; the skill and audit prompts own the research protocol. |

#### Bug history

Before designing a fix, compare the original intent with related reports and earlier attempts.
Keep searches and their limits in the local log. Cite findings that shape the fix in Problem or Lessons.

For example, if a timeout prevents hangs, explain why a fix for premature cancellation must still bound stalled work.

The design auditor checks each fix, including those in mixed changes. Skipping the investigation or omitting a decision-critical finding is high severity.
An inconclusive search alone does not block approval, but unresolved correctness risks still matter.

### Audit rule ownership

The task contract owns input fields. Specs define procedures and outputs.
Tasks supply deadlines and frame untrusted records.

- `design-criteria.md` sets the steps and entry format (2048-byte cap).
- `design-outline.md` defines whole-design checks.

| Section | Rule | Severity |
| --- | --- | --- |
| How it works | Opens with a one-line overview and a concrete example before the mechanism. | Missing overview or example first: high; other readability gaps: low |
| Related work | Opens with sourced best practice and stance, or evidence that none is established; one method table gives each stance a Reason and marks the chosen row Pick; cited Lessons close it. | Missing best-practice line or column: high |
| Projects column | Lists every eligible researched project under its cited methods; the auditor checks it against the log and sources. | Missing project or wrong grouping: high |

Mechanism and trade-off gaps keep their usual severity.

Required design, commit and push reviews run automatically.
Reviewers may receive private task inputs, including the design, research log, checkout paths, session identifiers and source evidence.
For example, changing a staged file can require a fresh audit without another prompt.

In Notion, place the Markdown table in a top-level code block.

`probe-privacy.md` repeats deliberately in both specs; privacy hooks detect addresses/key requests, with address-only WebSearch checks.

Expansion, encoding, file-backed payloads, and Codex-hosted WebSearch bypass the heuristic; [probe policy](../.agents/prompts/audit/probe-privacy.md) remains mandatory.

### Design advice

Each live PASS/FAIL needs fresh advice after required stop/reflection handling: ≤5 single-line items, ≤500 characters each, `Why:` evidence before `Try:`.

Reject severity labels/unresolved local anchors; outside evidence remains unchecked; advice never mutates verdicts or enters `prior_findings`.

Anchor checks read the design and tracked-file list from stdin, not the environment, so lists past Linux's 128 KiB exec string limit still resolve.

Recorded advice opens the edit gate without a human wait.

- The agent reports each advisory and advice item in its final reply and the PR.
- An item changes the design only after the human accepts it.
- Only advice from the advisor that would change the approach or scope requires asking before coding.

### Stage progression

[Shared guidance](../guidance/workflow.md#progression) makes each passed stage start the next one without asking.

| Handoff | Signal the agent receives |
| --- | --- |
| Design required → design audited | The denial says to research, write, register and audit it without asking; the Stop reminder below continues the turn once. |
| Design PASS → code | The advice prompt orders implementation once advice records. |
| Code → commit and push | Guidance, plus the Stop reminder below; no hook can tell finished code from work in progress. |
| Push → draft PR | Guidance, plus the post-push context when a feature branch has no PR; that context is silent when watching is off. |

The draft PR request has three limits:

- Only a push carries it; other watched remote writes, such as a PR comment, get none.
- A default-branch push gets none.
- The default branch comes from the local `origin/HEAD` pointer; a clone without it treats every branch as a feature branch.

The rule is guidance, not a gate. Gates that ask for a human choice keep their pauses.

### One prompt per gate rule

A rule that a hook prints lives only in the prompt which that hook renders.

- The shared workflow keeps rules an agent needs before any hook runs, such as the size target.
- Two hooks that report the same outcome render the same file. For example, the PR gate and the Stop hook both render `questions/pr-review-declined` after a review question expires.
- A prompt shared by several outcomes is worded so that it is true for each of them.
- A tool that reads `AGENTS.md` without running hooks does not receive hook-only rules.

| Shared prompt | Outcomes it covers |
| --- | --- |
| `questions/pr-review-declined` | A declined review, at the reply, the gate and Stop; an expired review, at the gate and Stop |
| `audit/commit-push-reflection-required` | Repeated commit, push or final-reply audit failures |
| `watch/watch-attach-compact` | Every attached watcher; long paths replace the PR URL with its number, and paths beyond that attach nothing |
| `subagent/subagent-intro` | One route or several routes |

### Stop reminders for a design-gate block and pending work

`scripts/continue-workflow.sh` runs in the Stop gate after timed confirmations and before the verdict check.

It first checks for a design-gate block from this session:

- The design gate records a block when it denies an edit for a reason the agent can resolve.
- Those reasons are: no design, an audit or advice due, a failed audit, a due reflection, or a due redesign.
- A stopped audit loop records nothing, because a human must choose.
- A binding error a human must fix, such as a missing provider token, still records a design-required block.
- The reminder's pause line bounds that case to one extra turn.
- At Stop, the record is deleted; on the same branch without a passed design, the turn continues once toward an audited design.
- The record lives in `.agents/state/design-gate-block-<session-scope>.json`; a malformed record is dropped silently.

Otherwise it checks pending work on a branch whose design passed:

| Condition | Result |
| --- | --- |
| The branch has no local design PASS with advice for the same content | Nothing |
| No uncommitted change, untracked file, or unpushed commit | Nothing |
| The work state equals the one stored for this session | Nothing |
| Otherwise | Store the state, then continue the turn with the reminder |

The work state hashes the head commit, the changed and untracked file paths, the tracked content difference, and the unpushed commit count.

- Staging or unstaging a change leaves the state unchanged, so it does not repeat the reminder.
- An overruled design has no PASS record and gets no reminder.
- Both Git reads use `--no-optional-locks`, so a Stop never takes the index lock.

Limits and guarantees:

- Each work state gets one reminder; a second Stop on the same state reaches the verdict check.
- The state lives in `.agents/state/workflow-reminder-<session-scope>.json`.
- The step reads local records only and never contacts the design provider.
- Its own read or write failures give no reminder and never block a Stop.
- Edits inside an untracked file do not change the state, since only its name is hashed.
- The reminder offers a second Stop for a permitted pause; it never commits or pushes.

### Design audit loop

`.agents/lib/design-audit.jq` counts FAILs per root/branch across rebinding; PASS or overrule resets the count.

`.agents/lib/audit-loop.jq` classifies the design and commit/push audit loops from their last two FAIL rounds ([design #563](https://github.com/boxlite-ai/agent-tooling/issues/563)).
The design gate and the commit/push checkpoint share it, so a loop that still shrinks waits for a human only at the limits in the table below.

| Class | Signal |
| --- | --- |
| `converging` | The latest FAIL left fewer blocking findings than the FAIL before it. |
| `stalled` | Not fewer, and a finding repeated. |
| `churning` | Not fewer, and every finding is new. |
| `infra` | The last two rounds ended in ERROR. |
| `none` | Fewer than two comparable rounds. |

A design finding repeats when its exact line returns; a history gate counts any registry ID that is still open.

| Condition / choice | Result |
| --- | --- |
| Edited content, same URL | Carry last FAIL's findings into the next task. |
| Converging FAIL: fewer blocking findings than the previous FAIL | Require reflection matching `.agents/lib/audit-reflection-contract.jq`, then audit again without a question. |
| Eligible stalled high-only FAIL with an unused referee | Reserve one fresh referee; ordinary audit authority remains required. |
| Eligible churning high-only FAIL with an unused Shrink | Reserve a smaller local draft; publication and complete ordinary review remain required. |
| Non-converging FAIL without automatic recovery, eighth FAIL, or FAIL after reflection choice | Stop as INCOMPLETE and ask for a human decision. |
| Redesign | Without recovery, reset the count; otherwise preserve actions and their failure budget; require a fresh draft and post it to the design URL. |
| Reflect again | Require reflection, post the revision to the design URL, then permit one more audit. |
| Overrule | Record `OVERRIDDEN`; retained `overruled:` findings are not re-raised. |
| No answer after five minutes | Keep edits blocked. |

The prompt hook records the human's first-line `design-decision: <request-id> <choice> <reason>` after checking the current request.

- Retry the blocked edit before posting: the choice is bound to the failed content, so posting first makes it stale.
- When the loop stops again or no answer arrives, keep any new draft unposted until a typed choice.

Neither design agent has a force-pass card; they gate edits, not turn completion or commits.

### Commit and push referee

A stalled commit or push loop gets one referee per cycle ([design #563](https://github.com/boxlite-ai/agent-tooling/issues/563)).
It is a fresh recheck of the open findings, never a verdict on the change.

| Rule | Behavior |
| --- | --- |
| When | The last recorded round is a FAIL, the class is `stalled`, and the cycle holds no earlier `REFEREE`. |
| Request | The commit gate renders `.agents/prompts/audit/commit-push-referee.md` for the usual auditor agent, after the reflection the history already requires. History accepts a `REFEREE` outcome whenever one is due; it does not check that the attempt carried this task. |
| Isolation | The task lists the open findings only; it carries no criteria and tells the referee to read no reflection. This is a prompt rule, not an enforced one. |
| Content | One disposition per open finding, `open` (upheld) or `retracted`; no new findings. |
| Retraction | Its evidence cites a file line such as `path:12`, or tool output in backticks; otherwise the record is refused. |
| Effect | Retracted findings leave the registry's open set; the FAIL before the referee then counts only upheld findings. |
| Standing | Not a PASS and not a failed round: the gate denies again, and an ordinary audit must still pass. |
| Human question | The native gate runs the referee before asking; the headless runner cannot launch one, so it asks as before. |

### Commit and push forced continuation

A stuck loop whose earlier open findings are all `high` lets the commit or push through as `UNRESOLVED` ([design #563](https://github.com/boxlite-ai/agent-tooling/issues/563)).
New high advisories never enter this loop.
It is never a PASS; the findings go to a ledger instead of a question.

| Rule | Behavior |
| --- | --- |
| When | At least three failures, the class `stalled` or `churning`, no referee still due, and the latest round a FAIL. |
| Severity | Every open registry finding is `high`; a missing severity counts as `critical`. |
| Critical | Any open `critical` finding keeps today's path: the human question, and silence keeps Git blocked. |
| Effect | The gate consumes the FAIL dossier and returns `UNRESOLVED: ...` as context, not as a permission decision. |
| Ledger | `.agents/state/audit-ledger.jsonl` gains one line per forced attempt, with each open finding's ID, severity and criterion. |
| Push | A forced commit earns no commit audit receipt, so its push is audited. |
| Open finding | A ledger finding on the branch, labeled `gate@head7:ID` such as `commit@3fe00d4:F1`, that no human has dismissed. |
| PR body | Each open finding on the PR's head branch must appear under `## Unresolved findings` by label; quotations do not count. |
| Final reply | When a reply omits an open label, the Stop gate asks once for a revision that lists it. |
| Dismissal | The human types the whole prompt `ledger-dismiss: <label> <reason>`; the reason is required, up to 280 characters. The prompt hook records it in the ledger, or says why it recorded nothing. |
| Unreadable ledger | PR creation and edits are denied, and the Stop gate asks the reply to report it, until the ledger is repaired or removed. |
| Issue filing | After a successful push, a hook files each unfiled entry with open findings as one issue in the `origin` github.com repository, at most three GitHub attempts per push, through `scripts/gh-write.sh`; entries kept local do not count. |
| Filing title | `Unresolved audit findings: <gate>@<head7> on <branch> (<attempt8>)`; a found issue with that title is recorded instead of creating another. |
| Kept local | No finding cites a `path:line` in the pushed commit, an email or temporary path appears, the origin is not github.com, or the create fails; the hook says why and never blocks. |
| Filing opt-out | `AUDIT_LEDGER_FILING=0`. |
| Headless runner | Unchanged: it cannot reach this branch and still asks. |

### Design conformance

The [commit and push auditor](../.agents/prompts/audit/commit-push-criteria.md#contract) must verify an exact match between the registered design and the final staged or outgoing tree.
It reads the design through `design-doc.sh show`, checks every requirement and chosen approach, and traces changes back to scope.

For example, if the design specifies three attempts, a staged limit of four fails even when an unstaged edit restores three.

| Comparison | Required verdict |
| --- | --- |
| All requirements and decisions match, with no extra scope | Continue the other checks. Details the design leaves open are unrestricted by this check. |
| Missing requirement, different decision or extra scope | FAIL with the design clause and implementation evidence. |
| Design unreadable or comparison incomplete, even at the deadline | FAIL with the missing proof. |

Both failures require `critical` severity in the report and review history, preventing [automatic continuation](#commit-and-push-forced-continuation).
The auditor judges conformance. The gate validates the report and its Git bindings.

- Linear/Notion reads need no browser login; `show [repo-root]` supports writable scratch with authoritative target binding.
- Substantive project documentation remains required for every PR; reviewers assess quality, and the design gate does not inspect documentation diffs.

### Editor scope

[The edit hook](../.agents/hooks/preflight-design-doc.sh) checks each distinct managed target worktree once per request. The tool directory anchors relative paths.

For example, a patch from A moves a file between linked worktrees B and C. Their shared installation provides one revision. Each branch needs its own approval.

```text
patch → source in B and destination in C → check B → check C → allow
                                             ↓          ↓
                                         block in B  block in C
```

- [Target resolution](../.agents/lib/edit_scope.py) follows links, checks their locations and destinations, and finds the nearest worktree for new files.
- The hook clears repository-local Git variables and asks Git for each target’s common directory.
- Linked worktrees share the [installed revision](../scripts/install.sh) under `agent-tooling/current` in that directory. Editing needs no separate installation in a linked worktree.
- The host checks the cached checkout offline and runs its own verifier. The commit and push gates still check each worktree’s Git hook configuration.
- With neither a local `.agent-tooling` directory nor a shared `agent-tooling` cache, a repository is unmanaged. The hook skips it without fetching a design or creating recovery files.
- Unmanaged targets and paths outside repositories leave the other checks intact. A mixed patch requires approval in each managed worktree.
- An incomplete installation, invalid local profile or conflicting hold blocks the edit. Repair the named installation before retrying.
- Missing targets in the payload, uncertain ownership, link loops and Git metadata block the request.
- On denial, complete registration or review in the named worktree. Only the matching session in that checkout can answer a pending decision.
- Retry the whole edit after recovery. A human overrule covers only the corresponding worktree and design.
- Shell commands, other clients, and arbitrary MCP writers remain outside this hook; workflow design requirements still apply.
- Shell execution retains host permissions and independent Git/PR checks; no research-command allowlist applies.

#### Auditor report writes

The design gate allows a native commit/push or verdict auditor to save its assigned report through `Write` or a single-file add/update patch.

A new prompt preserves the assigned report path for an open [commit or push review](../.agents/hooks/audit/state.md#history-acceptance) of the same Git change.
The auditor still cannot write another report. Closing the attempt ends permission to write the assigned report.

- `.agents/lib/audit-report-scope.sh` checks the repository, session, worker and open attempt, plus the verdict request for a verdict auditor, before allowing the exact report path.
- Aliases, links, special files, other reports, and unrelated agents still require design authority, as do deletes, moves, and mixed patches.
- The synchronous deadline Start publishes ownership through `auditor-control.sh publish-start`; asynchronous `monitor-start` only observes that ownership.
- The deadline still ends investigation, and Stop validates and records the report as PASS, FAIL, or an execution error.

### Result ownership

Run the exact action printed by the edit gate:

```sh
bash "/absolute/installed/plugin/scripts/design-doc.sh" run
```

The host Bash hook selects the role and launches a fresh CLI before the shell command runs. The command itself only reports status.

The configured model service can receive private inputs before shell approval, even if the host later denies the command.
Use a service trusted for the checkout. Its account and permissions can differ from the parent's.

Only an exact anonymous issue URL and body match lets the worker use prefetched research.
With a private design or mismatched issue, review proceeds with an empty research cache.

The hook distinguishes executable runner commands from literal arguments and quoted examples using the shared shell scanner.
Only the exact canonical action launches a worker; prefixes, suffixes, compound execution, and evaluated runner payloads are denied.

The scanner callback flushes the final word, classifies executable position, marks shell-consumed heredocs, and clears command arrays.
Recursive scans retain a detected denial; quoted data passed to readers or printers remains inert.
Command recognition preserves executable fragments attached to redirections and handles command-leading control words and quoted filename fragments.

Lookup-only command flags and Bash syntax checks stay inert; evaluated env splitting and shell options with operands are inspected.

Missing, invalid, or mismatched registration fails with a registration diagnostic and preserves the original record.

Source capture freezes current tracked text into a private Git tree, so tools read an immutable snapshot on demand.

```mermaid
flowchart LR
    A[Tracked regular text] -->|hash once| B[(Private bare repository)]
    B --> C[Private index and tree]
    D[(Consumer objects, read-only alternate)] -->|committed IDs and sizes| E
    C --> E[broker.json: path to blob IDs]
    E --> F[Read, search, and history tools]
```

- Example: `src/app.rs` edited after setup still reads as its setup-time blob; its committed blob reads through the alternate.
- `broker.json` holds blob IDs, so its size follows file count; its hash still binds every byte, because IDs are content hashes.
- Current text may total 256 MiB, keeping setup near 11 seconds inside its 30-second lease; overflow names the ceiling.
- Committed blobs are listed from size metadata and read only when requested; a committed blob with NUL bytes is listed but denied on read.
- Search runs `git grep` over the private tree and returns the first 50 matching lines in path order. A record cut by the output bound is dropped.
- Referee citations count cited lines through the same reader within one shared 10-second budget; a spent budget leaves citations unproven.
- The 64 KiB per-file limit, 10,000-file limit, tracked regular-file selection, and symlink protections remain enforced.

Malformed batch metadata aborts capture; missing and oversized committed blobs remain excluded.
Only private request files supply Git stdin; network operations retain null stdin.

The first run records an auditor result; the next edit requests an advisor before showing findings.
A matching human overrule retains its authority; an explicit run with complete automatic approval starts a fresh audit.

```mermaid
flowchart LR
    A[Exact Bash action] --> B[Host-owned supervisor]
    B --> C[Freeze public research]
    C --> D[Capture design and log]
    D -->|Audit, advice, referee| E[Freeze tracked source and launch fresh worker]
    D -->|Shrink| H[Reserve local design draft]
    H --> I[Publication and complete ordinary review]
    I --> D
    E --> F[Validate result under clone transaction]
    F --> G[Atomic result plus consumed task ID]
```

- Public `verdict` and `advice` commands exit 2; native Handback, Stop, and parent messages cannot publish.
- Automatic results require versioned provenance; advice references the exact verdict worker task.
- The v1 human key preserves provider trailing-newline normalization and absent-versus-deleted log semantics; automatic authority additionally checks an exact framed snapshot hash.
- Unproven results are retained as history and require fresh review; a fresh automatic audit revokes its earlier PASS before launch.
- One clone-wide directory lock serializes binding, log, human acceptance, and result publication across worktrees; existing atomic state helpers own replacement.

Python's standard library owns bounded streams, typed MCP messages, and Windows Job Objects; Bash/JQ retain validation and atomic state publication.
This runtime dependency avoids separate platform-specific JSON and process supervisors.

#### Worker profile

Any CLI release may run a worker; the runner checks the isolation each run reports instead of its version ([design #643](https://github.com/boxlite-ai/agent-tooling/issues/643)).

```mermaid
sequenceDiagram
  participant R as Worker runner
  participant C as CLI, any release
  participant B as Broker MCP
  R->>C: launch with restricted flags and the task
  C-->>R: system/init (Claude only) with tools, mcp_servers, plugins
  R->>R: wrong report or no report, so stop and publish nothing
  C->>B: mcp__probe__ calls
  C-->>R: each tool_use (Claude) or item.started (Codex)
  R->>R: non-broker action, so stop and publish nothing
  C-->>R: final result, then schema check and publication
```

| Check | Claude | Codex |
| --- | --- | --- |
| Isolation report | `system/init`: only `mcp__probe__*` tools, only the connected `probe` server, built-in plugins only, no skipped servers | Not reported by the CLI |
| Action guard | Each `tool_use` is `mcp__probe__*` or `StructuredOutput` | Each item is a `probe` MCP call or a passive item (`agent_message`, `reasoning`, `todo_list`, `error`) |
| Fail closed | A line that is not a JSON object, or no init before the first assistant message | A line that is not a JSON object, or any other item type |

- Launch flags stay the preventive control; the checks detect a release that ignores them and block publication.
- Unknown Claude event types pass, because only `tool_use` blocks act.
- Each published result records `cli_version`, so its release stays traceable.

The installed `.agents/design-worker-policy.json` holds optional pins:

| Key | Absent | Present |
| --- | --- | --- |
| `versions.<host>` | Any release runs | Only the listed releases run; others print `unqualified worker CLI version` |
| `models.claude` | The CLI default model | That model; the shipped policy pins the `sonnet` alias |
| `models.codex` | The top-priority listed API model from `codex debug models`; an unreadable catalog stops the run | That model |

Executable discovery uses fixed installation locations, including native Codex npm bundles; `PATH`, `CODEX_BIN`, and tool-call endpoint overrides cannot choose workers.
The runner hashes the CLI, interpreter, broker, policy, task rules, and generated startup inputs, rejecting replacements.

Claude uses restricted non-bare print, explicit settings, empty built-ins, and strict broker configuration, preserving host authentication.
Detected managed files, drop-ins, MCP configuration, OS policy, or nonempty remote caches require separate qualification and block the launch.
Codex disables user configuration, rules, hooks, shell, search, extensions, and delegation; a private model catalogue excludes independently registered capabilities.
Both use a neutral directory and receive no parent history.

The administrative policy can pin `executables` and `authentication` for a qualified deployment; keep credentials out of committed policy.
`offline_research: true` prohibits prefetch; the worker must report missing research coverage honestly.
Model proxy settings come from the validated user network file; public probes receive no inherited credentials or proxy configuration.

#### Broker and lifetime

The broker exposes tracked-source discovery, literal search, bounded reads, local history, and frozen research-cache reads.
It excludes untracked files, links, submodules, repository metadata, general shell, and arbitrary HTTP requests.
A clean Git object reader ignores replacements and grafts; fixed Git commands disable lazy fetches, filters, hooks, and pagers.

Anonymous public design content authorizes exact prefetch URLs and fixed index queries before private evidence is read.
Private providers get no outbound plan; workers cannot submit new queries or locators after seeing private material.
Transport requires public DNS answers, pinned IPv4 HTTPS peers, certificate verification, no redirects, and bounded streams.

Size limits must agree along the whole path, or the reviewer sees only part of a file ([design #858](https://github.com/boxlite-ai/agent-tooling/issues/858)):

| Limit | Value | When exceeded |
| --- | --- | --- |
| File the broker returns | 65,536 bytes | Omitted from the snapshot |
| Result Claude Code keeps inline | 500,000 characters, declared per tool as `anthropic/maxResultSizeChars` | Claude Code saves it to disk and shows a path; the reviewer calls `Read` and the guard stops the run |
| Tool result Codex keeps | 20,000 tokens, set in the worker's model catalogue | Codex cuts the middle and adds a `tokens truncated` notice |
| Worker output per stream | 16 MiB | The run is rejected |

- Example: a 61 KB makefile returns 62,565 characters, above Claude Code's 50,000 default but within the declared limit.
- A permitted file reaches at most 393,218 characters as JSON. Raising the file limit needs the other limits rechecked.
- On Codex 0.162.1, ordinary 64 KB prose and JSON files arrived whole. A quote-dense 64,572-byte JSON file, 107,733 characters encoded, lost part of its middle.
- Claude Code prints each result twice, so output grows at about double the text read.

A run stopped by the guard, an output limit or an invalid result saves `agent-tooling-design-worker-diagnostics.json` in the worktree's Git directory.
It holds the newest output of each stream, up to 30,000 encoded bytes, and the model Claude Code reported; `model` is null for Codex.
A run stopped at the hard deadline may save nothing, because its supervisor can end first.

An outer supervisor independently caps setup at 30 seconds; review uses `DESIGN_AUDITOR_TIMEOUT`, default 900, maximum 9,999 seconds.
Collection and cleanup each allow at most 30 seconds; the dedicated host hook allows 10,120 seconds.
The broker rejects research at the cutoff, while valid collection reports retain the owned deadline marker.

POSIX workers and brokers have separate in-group controllers; supervisor EOF or leader death terminates remaining group members.
Windows starts suspended workers inside kill-on-close Job Objects; broker descendants must remain inside the supervisor job.
Interruption, malformed output, stale content, duplicate delivery, and an accepted human decision cannot grant new authority.

Platform and authentication qualification must be recorded before release; fixture coverage does not establish native-host compatibility.
Fresh server-delivered policy and managed deployments need effective-policy qualification beyond these local source checks.
These are local workflow checks; same-user state tampering and forged private hook invocations remain outside the boundary.

### Design operations

Public commands clear reserved publication inputs; a reflection preserves the recorded worker proof.

| Design operation | Contract |
| --- | --- |
| Audit | Exact `design-doc.sh run` Bash action; the hook assigns a fresh auditor. |
| Advice | The same action assigns the advisor required by the current verdict. |
| Repeated FAIL | Submit `design-doc.sh reflect` or answer first-line `design-decision: <request-id> <Redesign\|Reflect again\|Overrule> <reason>`. |
| Codex question | Exact async payload/request-ID title; matching late answers count, silence blocks, changed design/history needs new request. |
| Provider auth | GitHub `gh`; Notion `NOTION_TOKEN`; Linear `LINEAR_API_KEY`; environment only. |
| Binding/content | Re-register after branch changes; Notion text must use top-level blocks. |

## PR description structure

`.agents/lib/pr-description.sh` checks create/edit/ready operations, drafts included, before acknowledgment handling.

| Requirement | Contract |
| --- | --- |
| Design link | Rendered anchor outside code exactly targets the registered canonical URL. |
| Preserved body | Fetch published text and match branch/HEAD, including metadata-only edits. |
| Explanation | Rendered level-two **How it works** has content before the next peer/higher heading. |
| Accepted content | Prose, lists, tables, diagrams; any independently qualifying matching section suffices. |
| Rejected content | Nested headings alone, quotes, comments, example headings, or placeholder-only/mixed placeholders. |
| Render bounds | 20 seconds, 64 KiB; failure blocks publication without consuming acknowledgment. |
| Unresolved findings | When the ledger holds open findings for the head branch, a level-two **Unresolved findings** section lists each `gate@head7:ID`; an unreadable ledger blocks. |

Hidden source URLs do not count; direct API/browser writes bypass this CLI boundary; example accuracy and relevance remain human review responsibilities.

### PR body files

Run the launcher from a Claude Code or Codex shell in the PR checkout. Use the plugin's installed path in place of `/path/to/plugin`.

```sh
bash /path/to/plugin/scripts/gh-pr.sh create --draft --title 'fix: keep approved text' --body-file ./pr.md
bash /path/to/plugin/scripts/gh-pr.sh edit 42 --title 'fix: keep approved text' --body-file ./pr.md
```

Omit `--draft` for a non-draft create. Put metadata and target flags after the title and body file.

| Boundary | Contract |
| --- | --- |
| Input | One regular UTF-8 file, up to 24 KiB. Reject symlinks, special files, stdin, and NUL bytes. |
| Checks | Apply the same writing, privacy, design, size, target, and review rules as inline PR text. |
| Review | When required, match the SHA-256 shown in the diagnostic to the reviewed file. A different body or session needs a fresh acknowledgment. |
| Publication | Pass the checked bytes to `gh` through stdin, including trailing newlines. |

Use a direct launcher call with the host's session environment. Direct `gh` commands require inline bodies.

## PR size and stacks

`.agents/lib/pr-target.sh` resolves one target for size, design, and review; `.agents/lib/pr-size.sh`/`.agents/lib/pr-size.jq` measure published GitHub comparisons.

| Target input | Contract |
| --- | --- |
| Checkout | `workdir` → tool `cwd` → event `cwd` → process cwd; explicit invalid directories deny. |
| Review state | Without directory metadata, review state lives under `CLAUDE_PROJECT_DIR`. |
| Alternate checkout | Literal `env -C /absolute/checkout` / supported `--chdir`; reject relative, dynamic, repeated, or other overrides. |
| Repository | Literal `--repo`/`-R`, `[HOST/]OWNER/REPO`, before/after subcommand. |
| Creation | Published head must match local HEAD; resolve fork network without guessing repository name. |
| Base | Explicit `--base`/`-B`, head branch `gh-merge-base`, then repository default. |
| Head | `--head`/`-H`, including `owner:branch`; separated, equals, attached short forms. |
| Edit/ready | Resolve PR refs, repository, number, body; omitted selectors preserve gh branch tracking. |
| Unsupported | Duplicate/dynamic targets, URL selectors, base-changing edits, environment overrides. |

Review authority binds host, repository, refs, commits, PR identity, and session; targets recheck before publication.

### Choice above 400 lines

The gate refuses the first attempt at each measured size and gives the agent the rules in [pr-size-choice.md](../.agents/prompts/pr/pr-size-choice.md). Repeating the command keeps the pull request whole.

For example, a new pull request adds 612 code lines for one feature that cannot be tested in parts. The agent records that reason in the description and repeats the command, which passes the size check.

- **Person:** the agent asks once only when instructions conflict or a missing requirement decides the outcome. It keeps the draft whole without waiting.
- **New pause:** a different line count, host, repository, base branch, head owner or head branch pauses again. A moved base commit or a newly created pull request does not.
- **Record:** `.agents/state/pr-size-shown.json` holds the last size shown. Later sessions in the same checkout share it. An unreadable record pauses again and an unwritable one refuses.
- **Limit:** the gate cannot prove the agent weighed the choice. The reason in the description and human review expose a poor one.

Creation becoming an existing PR changes identity; later GitHub writes cannot be atomic with the hook.

| Measurement | Rule |
| --- | --- |
| Count | Code additions, including comments/blank lines, configuration, generated files, unknown extensions, MDX, and build/dependency manifests. |
| Exclude | `*.spec.ts`, `*_test.go`, `tests/`, recognized prose, assets/data/logs, lockfiles; classifier owns exact list. |
| Renames | Test destinations excluded; otherwise either code name counts; repository attributes cannot override classification. |
| Completeness | Validate names/statistics; ≥300 returned files deny because GitHub may truncate even prose-only comparisons. |

Git pushes, API/browser writes, and stack commands bypass per-PR size checking; other publication checks still apply.

[Workflow](../guidance/workflow.md#pr-size-and-decomposition) owns decomposition; [tracking template](../.agents/prompts/pr/split-pr-tracking-issue.md) owns the plan.

Publish each layer through guarded commands, then `gh stack link` verified PR URLs with matching bases; issue creation has no gate.

## Author review acknowledgment

Trusted base/default-branch `.github/workflows/author-review.yml` invokes `scripts/pr-author-review.sh` → `.agents/lib/pr-author-review.sh` → `pr_author_review_run` independently of local hooks.

The bot addresses the eligible reviewer in one sentence and shows the [exact command](../.agents/prompts/pr/pr-author-review-reply.md).
The [How it works question](../.agents/prompts/pr/pr-review-question.md) stays in local review.

Review the diff and description, including drafts. Recheck the description after edits.

For example, two PRs can initially show the same command. The bot checks for a shared commit only after verifying a reply.
If the commit is shared, it replaces the command with a request for a distinct commit.

| Live state | Result |
| --- | --- |
| No current acknowledgment | Pending; convert ready PR to draft and verify mutation identity/state. |
| Eligible human's new, unedited `/reviewed <full-head-SHA>` comment | Success. Preserve draft until manually marked ready. |
| Changed head or edited/deleted sole acknowledgment | Pending/draft; fresh comment required. |
| Another open PR shares head | Pending/draft; distinct commit required. |
| API/malformed state or 1000-comment/PR bound | Pending where writable; handler error. |
| Closed PR / ordinary issue | No write. |
| Merge queue temporary commit | Carry forward required PR-admission status; no new acknowledgment. |

- Subscribe to PR opened/reopened/synchronize/ready/closed and comment created/edited/deleted; serialize per PR without canceling active runs, five-minute job limit.
- Recompute live state for human comments, including `/recheck-author-review`; ignore new bot comments, repair edited/deleted instruction comments idempotently.
- Revoke success before scanning; refetch matching comments, retry head races at most three times, and reject edited comments/bot substitutes.
- Acknowledged PRs and bot PRs without eligible humans show the result without a reply command. The human comment records acknowledgment.
- Require **Author reviewed the PR** from GitHub Actions in branch rules and queue admission; job name **Update author review status** cannot substitute.
- Exit 0 means acknowledged/irrelevant, 1 awaiting acknowledgment, 2 error; failed writes cannot revoke remote success and need investigation.
- Forks follow the same rules; SHA acknowledgment asserts review, never proves reading/description quality, and survives body edits; maintainer approval remains separate.

### Optional organization acknowledgments

By default, only a human matching the PR author's numeric GitHub ID qualifies.
Set `PR_REVIEW_ALLOWED_ORG` in the trusted workflow to the exact organization login of the nonfork base repository.
For example, `boxlite-ai` lets a human member acknowledge an external contributor's PR or a bot's PR in that organization.

| Membership source | Evidence required on both comment reads |
| --- | --- |
| No member token | GitHub reports [MEMBER](https://docs.github.com/en/graphql/reference/issues#commentauthorassociation) on the base repository comment. OWNER and collaborator access alone grant nothing. |
| `PR_REVIEW_MEMBERS_TOKEN` set | The commenter's numeric ID appears in both complete [organization member lists](https://docs.github.com/en/rest/orgs/members#list-organization-members), regardless of association. |

GitHub can hide private membership from repository tokens. To include private members, supply a separate installation token with organization Members read.
If minting fails, unset the allowed organization for that run. An empty token alone selects association mode.

The member token only reads membership. An empty, failed, malformed or oversized lookup leaves only human authors eligible.
The bot uses the latest lookup for its instructions, so a bot-authored PR shows no command when delegation is unavailable.

Each lookup allows 15 seconds and 100 pages of 100 members on runners with `timeout`.
The handler prefers an author across all pages and rechecks the selected comment ID and user ID before success.

Membership and configuration changes take effect at the next reconciliation.
After disabling delegation, post `/recheck-author-review` on affected open PRs before queue admission. Queued commits retain their admission decision.
