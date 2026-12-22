---
name: research-required
used-by: .agents/lib/user-question.sh
placeholders: command
---
## Research before asking

### Research

Apply `boxlite-research` before asking. Respect offline instructions and never send private details.

Run the command from this checkout with all remaining ask/URL pairs. Read the results before recommending an option.

```sh
{{command}} 'Exact ask?' 'URL'
```

### Response

For each remaining decision, use one line in the visible question or title. Keep the labels, separators, exact URL and ask. End the reason with a period.

```text
Recommendation — best option | Why — local fit. | Trade-off — cost | Source — [Project](URL) | Question — Exact ask?
```

### Missing evidence

State what you could not verify, what remains pending and what can continue. Never infer consent.
