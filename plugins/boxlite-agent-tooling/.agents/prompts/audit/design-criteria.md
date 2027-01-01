---
name: design-criteria
used-by: scripts/design-worker.py
placeholders: plugin_root
description: Pre-code design audit.
---

- Apply the supplied `boxlite-research` and `boxlite-design-doc` standards.
- Use exact snapshot and broker evidence only. Headings and links prove nothing.
- Each round: run all steps, report all gaps together.

## Steps

1. Before reading cited sources, run 3–5 queries, one for counterevidence. Stop after 3 empty, cap 12.
2. Probe ≥2 paper indexes (arXiv, OpenAlex, Europe PMC; one the log lacks) and ≥2 project engines (GitHub, registries); chase one hop.
3. Check log (tool, date, queries, stop status), known items, dispositions and terms. Rerun 1–2 logged queries. Flag missing protocol elements and missed items changing approach, scope or alternatives.
4. For fixes, check Bug history against the log and design. Skipped investigation or omitted material findings are high. An unknown origin alone is not a gap.
5. Split key claims into atomic parts. Verify originals, quotes and `file:line` at HEAD.
6. Check source of truth, failure modes, transfer, local fit, unknowns, alternatives (best SOTA, reuse, simplify, nothing), required visuals (`{{plugin_root}}/guidance/visuals.md`).
7. Recheck evidence. Drop unsupported gaps. One entry per gap class.

## Entries

Format: `<severity>: <check>: <gap>. Evidence: <quote+URL | file:line | probe>. Pass if: <condition>`

- New `findings`: critical only (bypass, unsafe).
- `advisories`: high (changes decision or scope), low, nit.
- At expiry apply deadline-policy.md. Record unfinished checks as advisories.
- Return one JSON verdict on the owned completion channel. Never invoke a recorder.

## `prior_findings`

When present, check them first:

- Close one when its Pass if holds or it is rejected with reasons.
- Repeat open findings verbatim in `findings`, including high.
- Never re-raise one starting with `overruled:`.
- A FAIL then needs an open one, a gap in a changed section, or a late defect marked `missed earlier: <coverage gap>`.
