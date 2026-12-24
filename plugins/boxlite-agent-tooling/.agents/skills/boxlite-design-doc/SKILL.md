---
name: boxlite-design-doc
description: Prepare, register and audit a design before coding.
---

## Research

Apply `boxlite-research` to frame the decision, verify sources and compare options. Preserve the design outline when distilling complex sources.

Resolve approach and correctness gaps before registration or coding. State each remaining unknown's impact and next check.

### Search protocol for every design

1. Name known items from outside the indexes first. The search must find them.
2. Search all sources below. Follow citations both ways.
3. Stop when a round or 3 queries add nothing. Record why.
4. Keep per-source logs out of designs. After registration run `design-doc.sh log < log.md`. Empty input deletes the log.
5. Apply the SOTA rules. Justify adopting, adapting or rejecting each relevant item. "None found" with a complete log passes.

| Source | Requirement |
| --- | --- |
| Paper indexes | ≥2; Scholar only supplements |
| Project engines | ≥2 |
| Web | Searched |
| Dependency specs | At the used version |
| Repo and upstream history | With failed attempts |

| Per-source log | Content |
| --- | --- |
| Fields | Tool, date, query count, stop status |
| Exact queries | Only for kept items and the stop run |
| Projects | Evidence and exclusions. Assigned reviewers may read the log. |

| SOTA | Rule |
| --- | --- |
| Papers | ≤24 months old or still leading |
| Projects | Active within 12 months with ≥2 adoption signals besides stars |
| Vendor docs | Prove existence only |

#### Bug history (fixes only)

Before design, investigate each fix, even in mixed changes.

- Trace Git history, PRs and reviews for intent, assumptions and how the bug arose. Identify the introducing change when supported. Bisect only when practical and useful.
- Search open and closed issues and PRs for similar reports, prior fixes and reverts. Compare causes before calling reports duplicates.
- Log citations, prior outcomes, unsuccessful searches, access limits and unknowns. Separate facts from hypotheses.
- In Problem or Lessons, cite history affecting the fix and behavior to preserve. Unknown origin alone need not delay design.

## Design

### Write

Outline:

| Section | Content |
| --- | --- |
| TL;DR | Problem → outcome |
| Problem | Current behavior or unmet need, concrete evidence, and impact |
| Scope | Constraints, non-goals, acceptance |
| Related work and lessons | Sourced best practice and stance first, or evidence none is established. One table row per method with Projects, trade-offs, stance, and Reason. Compare options per principles, including reuse, simplify, and no change. Mark Pick. Cite Lessons on failures, constraints, counterevidence, and effects. |
| How it works | Overview line, concrete example, and definitions first. Explain mechanism, outcome, and trade-offs. Give secondary changes subsections. Define, link, or explain project terms before use. |
| Validation | Claim or risk → check → expected result; observed versus planned; design-specific checks only |

- Projects: cite each eligible project assessed from primary sources for methods or relevant lessons under each method used or proposed. Use “No applicable method” for unmatched projects and “None” for empty cells.
- Put the table in a top-level Notion code block.
- Use `boxlite-writing`. Public artifacts and other delegates need public evidence or approval for the exact content and destination, or a typed gate choice covering them. Omit logs, search methods, irrelevant evidence limits, agent instructions, workflow, bookkeeping and tooling references.
- Form: 1–3 pages before coding. Prefer GitHub issues, then Notion, then Linear. Tracking issues qualify.
- Challenge assumptions. Keep the design aligned with final scope.

### Gate

Finish research before registration or implementation, including tests and shell. Never backfill. [Register](../../../CONTRIBUTING.md#pull-request-descriptions), store the log, pass `design-auditor`, and record `design-advisor` advice before code edits.
