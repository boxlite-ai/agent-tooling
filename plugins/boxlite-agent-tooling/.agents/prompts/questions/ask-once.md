---
name: ask-once
used-by: .agents/lib/user-question.sh
placeholders: question, fallback
---
Use `boxlite-research`. Ask once in plain text.

For ordinary decisions compare three options in an Option, Pro, Con table. Mark only the first (Recommended) and explain why it wins.
For fixed approvals keep the exact question and allowed replies.

Recommendation | Why | Trade-off | Source | Question

{{question}}

{{fallback}}
