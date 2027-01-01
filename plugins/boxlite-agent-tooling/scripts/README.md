## TL;DR

These commands manage consumer installation, design registration, audit history, timed confirmations, and recovery for unattended Claude runs.

## Running commands

Use `bash <plugin-root>/scripts/<script>`; `<plugin-root>` is the parent of
`scripts/`. Commands without a repository argument generally use the current
checkout. Consumer installation starts with `./.agent-tooling/install.sh`;
the [bootstrap templates](../../../templates/) supply that entry point.

Dependencies vary by command: Bash, Git, `jq`, and Perl cover shared operations;
provider access and recovery additionally use `gh`, `curl`, or `claude`.
Keep provider credentials in environment variables.

## How it works

The scripts provide command-line boundaries around shared libraries or coordinate
installation. For example, a checkout triggers this maintenance path:

```mermaid
flowchart TB
    sync["Git lifecycle<br/>sync-installation.sh"]
    valid{"Installation valid?"}
    refresh["Background refresh"]
    changed{"New remote revision?"}
    installer["Consumer install.sh<br/>Run setup.sh"]
    keep["Keep current revision"]
    sync verify@-->|"verify-installation.sh"| valid
    valid repair@-->|"No: foreground repair"| installer
    valid poll@-->|"Yes: when eligible"| refresh
    refresh resolve@-->|"Poll branch"| changed
    changed adopt@-->|"Yes"| installer
    changed retain@-->|"No"| keep
```

Refresh honors holds, interval checks, and a lock; `setup.sh` validates the profile and configures hooks; verification stays local and works offline.

Design, audit-history, and confirmation commands are separate entry points. Their
wrappers validate arguments and dependencies, then call libraries under
[`../.agents/lib/`](../.agents/lib/); the libraries own provider reads and state transitions.

## Installation and guidance

| Script / arguments | Responsibility and effects |
| --- | --- |
| [validate-profile.sh](validate-profile.sh) `<repository-root>` | Validate the consumer profile, origin identity, host activation declarations, and required tools; reject invalid setup. |
| [setup.sh](setup.sh) `[repo-root]` | Validate the profile, synchronize instructions, and configure worktree-local Git hooks. The installer owns revision adoption. |
| [verify-installation.sh](verify-installation.sh) `[repo-root]` | Check the recorded revision, hold, cache, and hook path locally; report stale refresh locks without removing them. |
| [sync-installation.sh](sync-installation.sh) | Git lifecycle entry point: repair broken adoption in the foreground, otherwise schedule a throttled background refresh. Failures do not block lifecycle events. |
| [install.sh](install.sh) | Adopt a validated revision; the consumer installer delegates here after initial setup. |
| [claude-plugin-bootstrap.sh](claude-plugin-bootstrap.sh), [codex-plugin-bootstrap.sh](codex-plugin-bootstrap.sh) | Shared host startup implementations selected by consumer loaders; check releases, reconcile the current host, and report reload requirements. |
| [codex-hook-reload.py](codex-hook-reload.py) | After an enabled upgrade or a [manual retry](../../../README.md#recover-from-repeated-codex-hook-failures), verify the local daemon's hook inventory against existing approvals before asking Codex to reload user settings. |
| [refresh-installation.sh](refresh-installation.sh) `[--if-due] [repo-root]` | Serialize refresh and adoption. `--if-due` also honors refresh opt-out and the polling interval. |
| [sync-guidance.sh](sync-guidance.sh) `[--check\|--check-current\|--force] [repo-root]` | Splice canonical workflow into consumer instructions. `--check` validates integrity; `--check-current` also rejects stale content; `--force` permits updating modified instruction files. |
| [check-writing-ownership.sh](check-writing-ownership.sh) `[repo-root]` | Check generated guidance and scan repository Markdown for copied rules owned by `boxlite-writing`. |

Lifecycle-triggered installs defer instruction edits.

- Run the consumer installer explicitly to update committed guidance.
- Lifecycle events attempt background refresh at most once every 15 minutes, sharing the stamp with session startups.
- `AGENT_TOOLING_REFRESH=0` disables automatic checks and `AGENT_TOOLING_REFRESH_MINUTES` changes the interval.
- Failed network attempts back off too; invalid profiles fail.
- A busy refresh skips without breaking its lock.

Network commands share their phase deadline: 30 seconds for refresh, 120 seconds for host reconciliation.

- Each command may use the time left in its phase, so a slow marketplace refresh can finish.
- `AGENT_TOOLING_COMMAND_TIMEOUT_SECONDS` caps each command at 1–30 seconds; other values fail closed.
- The consumer loader's first-install fetch relies on its caller's deadline.
- Native CLI failures are visible; an updated repository and a host installation are separate transactions.

## Installation runtime

### Consumer to tooling

Consumers float on `tooling.ref`, run recorded `.git/agent-tooling/current`, and access network only through bootstrap/refresh; `.agent-tooling/hold` freezes adoption at a valid lowercase full SHA.

`.git/agent-tooling/.refresh.lock` serializes refresh; busy skips; hour-old abandoned locks warn through verification without automatic removal.

### Interrupted installation

On supported local macOS and Linux filesystems, setup inherits the installation lock. A retry can recover after the last writer exits.

- The lease is an `flock` on `.install.guard`; keep that file in place.
- Windows, network mounts, and unidentified filesystems use the `.install.lock` directory. Before removing a stale one, verify the installer and any setup children have stopped.
- The consumer loader delegates to the cached runtime when present, preserving its update deadline.

### Lifecycle environment

`.agents/lib/git-environment.sh` clears repository-local Git variables and `GIT_NAMESPACE` after capturing consumer root, before sync/refresh enters it.

Discovery/cleanup failure prevents installation; lifecycle sync stays nonblocking; chained hooks retain parent environment, global Git/transport settings remain available.

### Offline installation repair

`scripts/install.sh` validates the recorded cache under the installation lock, runs revision check/setup, then the verifier; an invalid cache or profile denies.

Repair restores worktree hooks without changing adoption/history/check timestamp; host bootstraps suppress initial probes but surface repair/refresh failures.

### Linked-worktree plugin repair

Claude project update can leave the current linked-worktree record stale; bootstrap uninstalls with `--keep-data`, reinstalls, and restores tracked settings byte-for-byte.

Restoration is armed before uninstall; persistent staleness/error keeps session blocked; restoration failure retains/names backup.

### Startup updates

Consumer templates select the host implementation by recorded SHA. Without a cached runtime, the installer loader fetches the named release and runs its `scripts/install.sh`.

| Owner | Contract |
| --- | --- |
| Released templates | Load the adopted runtime; automatic runs never overwrite tracked files. |
| `.agents/lib/plugin-bootstrap.sh` | Shared release/adopted-runtime lookup; initialize failure state, refresh, then transfer original input to adopted implementation. |
| Host reconciliation | Reconcile a host plugin version that differs from the adopted one; with refresh off or a hold, a mismatch fails and names the repair; Claude `--check` reads session state only and names `/clear` or a new session as the retry. |
| `scripts/refresh-installation.sh --if-due` | Shared locked polling stamp includes failures; a failed adoption keeps the recorded revision only while profile and installation validate. |
| `.agents/lib/tooling-command.sh` | Process-group TERM/KILL/reap; 30-second poll/adoption, 120-second host reconciliation including repair. |

Shell owners release locks on EXIT/INT/TERM; SIGKILL may prevent cleanup; no hot replacement of loaded sessions or automatic stale-lock recovery is claimed.

## Release maintenance

| Change | Required action |
| --- | --- |
| Release | Bump generic/Claude/Codex/OMP manifests and both version fields in Claude/Copilot marketplaces; Codex marketplace follows `main`; `git grep -n '"version"' -- '*plugin.json' '*marketplace.json' '*/package.json'` must show eight equal values; `make test:writing test:parity test:architecture test:skills` must pass. |
| Merge after a bump | It shares that version, so hosts that installed it never load the merge; bump again before adoption. |
| Auditor task/dossier format | Bump version so stale sessions request reload instead of receiving incompatible tasks. |
| Host packaging | Run parity, including symlink-free copies; install/reinstall using real CLI in empty isolated Codex home, checking fresh `skills/list` and `hooks/list`. The Codex marketplace fetches GitHub `main`. To test an unreleased version, commit it on `main` in a scratch clone with `source.url` set to that clone, then add the clone as the marketplace. |
| Consumer adoption | Run `.agent-tooling/install.sh`, refresh host plugin, then reload/start a new task. |
| Verification | Separately check recorded revision, worktree hook path, managed guidance, and installed version; preserve holds/unrelated edits. |

Host parity checks seven version fields. Include the OMP `package.json` in the release search to verify the eighth.

For a new skill, check its path in Codex `skills/list`. A personal copy can have the same name.
For example, confirm that `boxlite-user-interface/SKILL.md` comes from the installed plugin and that its directory contains `references/sdk-parity.md`.

### Try unreleased code live

Run the checkout's hooks in a real session before releasing them.

| Host | Method |
| --- | --- |
| Claude Code | `claude --plugin-dir <checkout>/plugins/boxlite-agent-tooling` [replaces the installed copy](https://code.claude.com/docs/en/plugins/loading#name-conflicts) for that session. |
| Codex | Review `hooks/codex-hooks.json`, replace its root variable with the checkout's plugin path, then pass each event as `-c hooks.<Event>=<TOML>` to `codex exec --ignore-user-config --dangerously-bypass-hook-trust`. |

For example, a changed pull request gate should leave its state file under `.agents/state/` after the session tries to open a pull request. If the file is missing, first check that the hooks loaded.

A timed Stop hold needs an idle session. For example, ask a question researched with `--ordinary` and send no reply for 5 minutes: one apply instruction should follow. That proves the host allows repeated Stop blocks.

A design reviewer change needs a review that reads a large file. On Claude Code, which keeps 50,000 characters inline by default:

1. In a scratch repository, track an ASCII file of 51,000 to 65,000 characters with one long line in the middle.
2. Start the session with the command above. Register a design that misstates text after column 500 of that line.
3. Run the review and read the recorded audit.

| Result | Meaning |
| --- | --- |
| A finding or advisory reports the wrong fact | The reviewer read that part of the file; search shows only the first 500 characters of a line. |
| The run stops with `non-broker tool call: Read` | Claude Code saved the file to disk instead of passing it inline. |

The Codex method tests hooks, not packaging. Use the **Host packaging** row for that.

Installers never rewrite tracked loaders; a breaking release follows [the upgrade steps](../../../README.md#upgrade-across-a-breaking-release).

Check Claude installation by exact `projectPath`; updating one linked worktree can leave another stale.

Transcript discovery and runner contracts: [audit configuration](../.agents/hooks/audit/README.md), [proof/routing](../.agents/hooks/audit/architecture.md#audit-producers), [review criteria](../.agents/hooks/audit/architecture.md#commitpush-review-criteria).

`full-transcript` fixtures prove handoff/access, not live model behavior; verify native hosts/platforms separately after adoption.

## Design, review, and audit history

| Script / arguments | Responsibility and effects |
| --- | --- |
| [design-doc.sh](design-doc.sh) `register <URL>`, `check`, `run`, `shrink FILE`, `log`, `reflect`, or `show [repo-root]` | Bind and inspect designs, request an owned worker or local Shrink, or store completion metadata/log/reflection; standalone worker-result submissions are rejected. |
| [api-compatibility.sh](api-compatibility.sh) `inspect\|inspect-push\|check\|push [repo-root] [base-ref]` | Check `*openapi*.yaml` changes, require user confirmation to skip breaking/default enforcement, and export per-file request-audit evidence; see [commands](api-compatibility.md). |
| [writing-structure.sh](writing-structure.sh) `commit [repo-root]` | List the writing-structure violations a commit adds to staged Markdown. Exit 0: none or skipped; 1: listed on stdout; 2: a file could not be measured. See [staged Markdown](../docs/writing-checks.md#staged-markdown). |
| [pr-author-review.sh](pr-author-review.sh) `<github-event.json>` | CI publisher: update the author-review check and prompt, and return an unacknowledged PR to draft. Exit 0: acknowledged/irrelevant; 1: awaiting acknowledgment; 2: API/validation error. |
| [audit-reflection.sh](audit-reflection.sh) `prepare\|record\|status\|submit\|next-action STATE` | Read bounded request JSON; persist audit transitions or return the next Git retry action as JSON on stdout. |
| [audit-reflection-gate.sh](audit-reflection-gate.sh) `CONTEXT OPERATION [ATTEMPT_ID]` | Adapt audit history to scoped gates: validate context, snapshot evidence, and reconcile outcomes; payload JSON arrives on stdin. |
| [validate-audit-dossier.sh](validate-audit-dossier.sh) `verdict\|commit\|push HISTORY [DOSSIER]` | Read-only candidate validation; `-` means no history or dossier on stdin; writes no audit state or approval. |
| [read-verdict-index.sh](read-verdict-index.sh) `REPO_ROOT SESSION_ID TRANSCRIPT` | Read-only checkpoint lookup for a resolved source. Exit 0 prints a tentative offset, 1 means no usable hint, and 2 means invocation or setup failed. |

Before delivery, run the validator with the task's immutable history input and candidate.

- It checks shape, captured bindings, coverage, dispositions, and reflection through the parent's shared rules.
- Correct errors and rerun within the audit deadline.
- Success emits `{"valid":true,"scope":"history"}`; without history it reports `scope:shape`.
- The parent still checks live state and controls acceptance.
- Exit codes: 0 valid, 1 invalid candidate/history, 2 usage, dependency, or input-read failure.
- Reads reject NUL and unsafe file types; limits are 1 MiB for dossiers, 10 MiB for history, and five seconds for stdin.
- No network or Git operation is needed.

`check` revalidates the registered design; `show [repo-root]` also prints it without changing directory. Owned design workers receive the same authenticated snapshot through the supervisor, without a browser login. Registration steps: [Contributing](../CONTRIBUTING.md#pull-request-descriptions).

Native auditors use the [audit-history procedure](../.agents/prompts/audit/git-audit-history.md).
History CLI context holds `repo_root`, `session`, `branch`, `gate`, and `epoch` for verdict
only; use the prescribed operations, never edit state files.
See [state contracts](../.agents/hooks/audit/state.md#state-files) and the
[author-review workflow](../../../.github/workflows/author-review.yml).

## Confirmations and recovery

| Script / arguments | Responsibility and effects |
| --- | --- |
| [timed-user-prompt.sh](timed-user-prompt.sh) `request\|status\|renew\|consume\|fallback STATE SPEC_OR_ID [RENEWAL_INSTRUCTION]` | Persist confirmation deadlines, exact human responses, consumption, and expiry; renewal requires the user's explicit instruction. |
| [claude-with-timed-prompts.sh](claude-with-timed-prompts.sh) `[claude args...]` | Launch Claude with this plugin; configure native question timeout for supported local sessions and disable Remote Control there. |
| [continue-timed-prompts.sh](continue-timed-prompts.sh) | Called by the Stop gate with hook JSON on stdin; emit a continuation for pending confirmations or their timeout fallback. |
| [continue-workflow.sh](continue-workflow.sh) | Called by the Stop gate with hook JSON on stdin. Continue once after a recorded design-gate block while no design has passed; otherwise continue once per work state when a branch with a passed design has uncommitted or unpushed work. |
| [resume-on-network-error.sh](resume-on-network-error.sh) `[--max-restarts N] [--max-wait SECONDS] [--probe-url URL] [--] <prompt> [claude args...]` | Supervise `claude -p`, retry eligible API failures within budgets, and print final result JSON. |

Git preparation checks the non-converging-loop decision under the history lock.

- `next-action` reports the same decision without creating an attempt.
- Five-minute expiry permits one reflected retry, preserving failed outcomes.
- See [retry choices](../.agents/hooks/audit/README.md#commitpush-retry-choices).

The recovery wrapper needs [record-api-failure.sh](../.agents/hooks/record-api-failure.sh) and a matching `CLAUDE_PROJECT_DIR`.

- Defaults allow 50 restarts and six hours of total waiting; unknown failure kinds get a smaller budget.
- Run it with `--help` for exit codes.
- Interactive recovery uses a separate [StopFailure hook](../.agents/hooks/resume-after-api-failure.sh).

See [timed confirmations](../docs/timed-confirmations.md#timed-confirmations) for supported
host modes and response rules.

## Tests

Run suites from the repository root, for example:

```sh
bash plugins/boxlite-agent-tooling/tests/scripts/design-doc.test.sh
bash plugins/boxlite-agent-tooling/tests/scripts/sync-guidance.test.sh
bash plugins/boxlite-agent-tooling/tests/scripts/refresh-installation.test.sh
make test:bootstrap
```

- Installation also uses [`tests/bootstrap/install.test.sh`](../../../tests/bootstrap/install.test.sh) and [Git lifecycle tests](../tests/git/lifecycle.test.sh).
- `audit-history-*.test.sh`, [the audit reconciliation suite](../tests/scripts/audit-reconciliation.test.sh), and `audit-reflection-*.test.sh` cover shared history. `claude-timed-*.test.sh` cover launcher and question integration.
- [Audit fixtures](../tests/audit/fixtures/) supply test helpers.
