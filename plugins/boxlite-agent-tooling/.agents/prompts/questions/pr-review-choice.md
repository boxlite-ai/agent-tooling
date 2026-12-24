---
name: pr-review-choice
used-by: .agents/lib/pr-review-choice.sh
placeholders: route, deadline
---
Show diff and description. Apply boxlite-research. Ask once.

{{route}}

Unix deadline {{deadline}}. Wait up to 60s per check. Keep draft or uncreated unless the hook records approval.
