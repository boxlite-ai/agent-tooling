---
name: pr-size-choice
used-by: .agents/lib/pr-size.sh
placeholders: lines, ask
description: Let the agent keep or split a PR above the size guideline.
---

PR size: {{lines}} added code lines; guideline 400. You decide, by the first matching row:

1. The PR already exists: keep it whole. Put further independent work in a new PR.
2. The user's instructions conflict, or the answer needs a requirement they have not given: use Ask below and keep the PR whole as a draft.
3. Two or more parts are useful and pass their tests alone: split. Follow `.agents/prompts/pr/split-pr-tracking-issue.md` in the installed plugin.
4. Anything else: keep it whole.

An explicit user instruction overrides every row.

To keep it whole, retry the same command. For a new PR, first state the reason in its description.

This size pauses once. Other gates remain.

## Ask, for row 2 only

{{ask}}
