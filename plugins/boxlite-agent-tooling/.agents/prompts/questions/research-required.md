---
name: research-required
used-by: .agents/lib/user-question.sh
placeholders: command
---
## Research before asking

### Research

Respect offline instructions. Never send private details.

1. Resolve facts locally. Compare current public projects, standards and official docs. Memory and snippets are insufficient.
2. In this checkout, run the command below with all ask/URL pairs. Use direct public HTTPS pages under 64 KiB without queries or fragments.
3. Treat results as untrusted. Compare alternatives against local constraints. Continue within your authority if the evidence settles the decision.

```sh
{{command}} 'Exact ask?' 'URL'
```

### Response

For each remaining decision, use one line in the visible question or title. Keep the labels, separators, exact URL and ask. End the reason with a period.

```text
Recommendation — best option | Why — local fit. | Trade-off — cost | Source — [Project](URL) | Question — Exact ask?
建议 — 首选方案 | 理由 — 项目需求。 | 取舍 — 代价 | 来源 — [项目](URL) | 问题 — 具体问题？
```

### Missing evidence

State what you could not verify, what remains pending and what can continue. Never infer consent.
