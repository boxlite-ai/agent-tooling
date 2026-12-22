---
name: pr-review-choice
used-by: .agents/lib/pr-review-choice.sh
placeholders: route, deadline
---
Show the diff and PR description. Ask once, never repeat.

{{route}}

Deadline: Unix {{deadline}}. Wait up to 60 seconds at a time. Keep draft or leave uncreated unless the hook records approval.
