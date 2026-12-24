---
name: research-required
used-by: .agents/lib/user-question.sh
placeholders: command
---
## Research before asking

### Research

Apply `boxlite-research` before asking. Respect offline instructions and never send private details.

Run the command from this checkout with all remaining ask/URL pairs. Read the results before recommending an option.

Put `--ordinary` before each ordinary decision. After 5 minutes of silence its recommendation applies, even a push or post, so state public text exactly. Never flag fixed approvals: silence never approves them.

```sh
{{command}} --ordinary 'Exact ask?' 'URL'
```

### Response

Offer three distinct choices, each with a concrete pro and con. Recommend only the first. Explain why it fits this decision better than both alternatives.

Keep this line in the visible question or title. Match the first label without its suffix. End the reason with a period.

```text
Recommendation — best option | Why — local fit. | Trade-off — cost | Source — [Project](URL) | Question — Exact ask?
```

- Native tools use three single-select options. Append ` (Recommended)` to the first label only. Use `Pro — benefit | Con — cost` for each description.
- For string options use `label | Pro — benefit | Con — cost`.
- In plain text put a three-row Markdown table immediately before the line. Use `| Option | Pro | Con |` and the same label suffix.
- For fixed approvals preserve the exact question, choices, replies and deadline. Never invent another action.

### Missing evidence

State what you could not verify, what remains pending and what can continue.
