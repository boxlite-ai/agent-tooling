# Writing checks

## TL;DR

Stop and GitHub hooks share writing checks. The writing skill owns the prose rules.

See the [entry points](../ARCHITECTURE.md#entry-points) for the hooks that run these checks.

## Form selection

The hooks below check syntax and limits, not whether a form answers the reader's question; review that against `boxlite-writing`.

## GitHub writing

`.agents/lib/github-writing.sh` checks recognized `gh` PR/issue/discussion bodies, comments, reviews, close/reopen text, release notes, and REST body/description fields.

| Check | Contract |
| --- | --- |
| Structure | Every inspected body keeps the [structure limits](#structure-limits), TL;DR or not; one denial lists summary and structure fixes. |
| Summary | Inspected bodies need ≤39-word TL;DR; comments, reviews, and close/reopen text ≤80 words are exempt. |
| Counting | Unicode-aware; Chinese/Japanese characters count individually; table words contribute to totals. |
| Bounds | Empty text fails; no document word cap or shared character ceiling; snapshot/render limits remain separate. |
| Privacy | Scan titles and bodies of any length, including fences/comments; errors deny without echoing private text. |
| Privacy limits | Detect context/memory markup, explicit private attribution, home paths, and agent-context paths; no provenance or general secret guarantee. |

Only peer/higher headings end summaries; nested headings cannot reset them; denials reference `boxlite-writing` without consuming acknowledgment.

- Privacy also checks rendered author-review bot comments. The [ledger issue filer](design-and-pr-gates.md#commit-and-push-forced-continuation) is the only automatic public posting exception.
- Credentials and permissions are unchanged; [workflow disclosure policy](../guidance/workflow.md#disclosure) covers facts, paraphrases, attachments, and unsupported publishing routes.
- Table-delimiter parsing stays linear, preserving Unicode whitespace, colons, escaped pipes, and matching cell counts; `tests/lib/reply-summary.test.sh` covers correctness/performance.

### Shell inputs

The scanner supplies literal argv without execution, using per-command gh 2.92.0/pflag v1.0.10 specs in `_github_writing_spec`.

| Input | Decision |
| --- | --- |
| Literal inline text | Inspect before publication. |
| Direct body file, stdin, editor, generated text, GraphQL mutation | Reject because final text is unavailable. Use a guarded file launcher when supported. |
| Read-only / body-preserving command | Pass, including close/reopen without comments. |
| Unknown option, missing value, invalid boolean | Diagnostic naming option and `gh help`; no writing reminder. |
| Reached `-h` or final true `--help` | Pass literal argv, including PR create/edit/ready. |
| Portable plain output redirect | Remove from argv: optional fd 1/2, `>`, `>>`, `>|`, duplication/closing. |
| Input/ambiguous redirection or unsupported launcher | Remain nonliteral; visible writes fail closed. |

Escapes remain tracked (`\2>&1` stays argv); GraphQL detection skips strings/comments and recognizes ignored separators; new gh options require regenerated specs.

Other clients, script files, browser writes, and later bot edits remain outside this hook.

### Guarded text files

Use `gh-write.sh` for issue create, edit, and comment, PR comment and review, and release create and edit. Put the file flag immediately after the operation, then add the usual selectors and metadata.

```sh
bash /path/to/plugin/scripts/gh-write.sh issue edit --body-file ./issue.md 42
bash /path/to/plugin/scripts/gh-write.sh release create --notes-file ./notes.md v1.2.3 --draft
```

- Use `--body-file` or `--notes-file` as applicable, or `-F`. Supply a regular UTF-8 file up to 24 KiB.
- The launcher checks one snapshot and sends those exact bytes to GitHub CLI over stdin.
- Release writes accept one tag. Release assets and other text sources are outside this launcher.
- Use [`gh-pr.sh` for PR create and edit](design-and-pr-gates.md#pr-body-files).

### Writing ownership

`scripts/sync-guidance.sh` generates workflow references, never skill copies; its revision/hash depends only on workflow text.

A merge conflict inside the generated `AGENTS.md` block needs the script, not a hand edit:

1. Resolve `guidance/workflow.md` first.
2. In `AGENTS.md`, delete the conflict markers and keep one `guidance:begin` line and one `guidance:end` line. Either side works.
3. Run `bash plugins/boxlite-agent-tooling/scripts/sync-guidance.sh --force .` from the repository root to rewrite the block and its hash.
4. Run `make test:guidance-check`. A stale hash fails this check and blocks commits as a hand edit.

- Host discovery loads the skill; hooks/reminders do not read its body, so absence does not suppress the reference.
- `scripts/check-writing-ownership.sh` checks current guidance and tracked/untracked Markdown for copied eight-word passages or complete five-to-seven-word rules.
- Only verified root instruction blocks and fenced examples are exempt; diagnostics locate copies; paraphrases remain review work.
- [Writing CI](../../../.github/workflows/writing-ownership.yml) runs ownership, reference-delivery, TL;DR, and word-count tests on Linux; branch-rule enforcement is separate.
- Stop fixtures probe user/PID namespaces; CI permits `/usr/bin/unshare` through AppArmor.

## Mandatory summary

`.agents/lib/concise-writing.sh` validates the opening TL;DR for prose replies over 80 words. The [writing skill](../.agents/skills/boxlite-writing/SKILL.md) owns the prose rules.

| Check | Contract |
| --- | --- |
| Heading/content | ATX heading outside fences/quotes/comments; paragraph first, opening with word/emphasis/link/inline code. |
| Invalid first block | List, break, definition, setext heading, table. |
| Summary | Entire section ≤39 Unicode-counted words; denial states failure and literal fix/count. |
| Reminder | Append skill reference unless `no-hint`; GitHub caller supplies its own reminder. |
| Stop continuation | Check only when `stop_hook_active` is false; one correction maximum, then continue other gates. |
| Missing/empty text | Missing uses bounded transcript; unreadable/truncated denies even on continuation; explicit empty never replays prior text. |

Stop skips the summary, structure and [question](timed-confirmations.md#research-before-asking) checks when the entire reply is one JSON object. For example, `{"result":"One. Two. Three. Four. End"}` can go directly to a caller that expects an object. Both a supplied reply and the last reply recovered from a transcript use this rule.

Surrounding JSON whitespace is fine. Arrays, scalar values, malformed JSON, multiple objects, fenced examples and objects with surrounding prose still get these checks. The reader uses `JSON::PP` with its normal depth limit and distinguishes a literal NUL from a valid `\u0000` escape.

Ledger reminders still apply. Stop keeps the original payload for confirmations, pending work and verdict checks. It cannot retract streamed commentary.

## Structure limits

`.agents/lib/reply-summary.pl` measures the [writing skill](../.agents/skills/boxlite-writing/SKILL.md) limits; `.agents/lib/reply-summary.sh` owns the numbers, and its test ties them to the skill text; `.agents/lib/concise-writing.sh` words the correction ([#419](https://github.com/boxlite-ai/agent-tooling/issues/419)).

| Check | Contract |
| --- | --- |
| Limits | ≤3 sentences per prose block or list item; ≤25 words per sentence; lists of 2–7 items, sub-lists of 2–3, at most 3 levels; tables of 2–5 columns. |
| List boundaries | As in [CommonMark lists](https://spec.commonmark.org/0.31.2/#lists), a new bullet character (`-`, `+`, `*`) or ordered delimiter (`.`, `)`) starts a new list at that level, so numbered steps followed by bullets count as two lists ([#473](https://github.com/boxlite-ai/agent-tooling/issues/473), [#652](https://github.com/boxlite-ai/agent-tooling/issues/652)). |
| Splitting | Perl 5.22+ `\b{sb}` (UAX #29) after masking code spans, URLs, link targets, and abbreviations; a forced break before `#`, a digit, or inline code after terminal punctuation. |
| Skipped | Fences, HTML comments, headings, table cells, blockquotes; the TL;DR and Chinese/Japanese sentences skip the word limit. |
| Scope | [Stop prose](#mandatory-summary) of any length, inspected GitHub bodies and staged Markdown. Design registration checks only the summary. |
| Correction | One message lists up to five violations and counts the rest; Stop names the skill once; a checker failure fails closed, and Stop exits 2. |
| Bounds | Whitespace and long punctuation runs collapse before splitting, so parsing stays linear. |

GitHub CLI and fetched design content keep independent mandatory checks; shared guidance applies across unsupported surfaces too.

### Staged Markdown

`scripts/writing-structure.sh commit [repository]` reports the violations a commit adds, and the commit gate runs it before requesting any audit ([design #575](https://github.com/boxlite-ai/agent-tooling/issues/575)).
A prose slip then costs seconds, not an audit round.

| Case | Result |
| --- | --- |
| Staged `*.md` file added, modified or renamed | Measured as staged and as in `HEAD` (a renamed file against its old path); only lines absent from the `HEAD` report are listed. |
| Unchanged violating block | Not reported, so existing text never blocks a commit. |
| Extended violating block | Reported, because its count changed. |
| Any listed line | Exit 1; the gate refuses the commit with `recover`, shows the first five lines with a count of the rest, and writes no audit task. |
| Merge, cherry-pick or revert in progress, push, or `COMMIT_WRITING_CHECK=0` | Skipped. |
| Copied file under `references/` whose bytes match the SHA-256 in the staged `references/sources.json` beside it | Skipped, because upstream text must stay byte-identical; an edited or unrecorded file is measured ([design #747](https://github.com/boxlite-ai/agent-tooling/issues/747)). The hash is self-recorded, so the commit audit, not this check, compares copies with upstream ([#753](https://github.com/boxlite-ai/agent-tooling/issues/753)). |
| File over 1 MiB or unreadable | Exit 2 naming the file; the gate refuses the commit. |

Each line reads `path: rule count (limit N): excerpt`.
The auditor still reviews prose; commits made outside the agent hooks are not checked.
Gate test cases that run inside the developer's checkout set `COMMIT_WRITING_CHECK=0`, so a staged slip there cannot decide them (#587).
