---
name: boxlite-frontend-engineering
description: Design, build and review React, TypeScript and Tailwind UI with required copy and axe checks.
---

# BoxLite Frontend Engineering

Apply `boxlite-clean-code` for general design and test quality.

## Precedence

- The repo's design system, tokens, components, lint and tsconfig win over this skill; say when they do.
- Restate the rules that matter in your plan; rules read once are often dropped.
- No page templates: build from the task's real content and components.

## Plan new UI

1. Name the subject, audience, and the screen's main job.
2. Without a design system, write tokens first: 4–6 named colors, type roles, one spacing base, a layout sketch.
3. List every state and plan its [UI copy](#ui-copy). Include empty, loading, error, success, and long or missing content.
4. Compare the plan with generic defaults in the [Anthropic guide](references/anthropic/frontend-design.md); change what any page would get.
5. When the brief leaves the visual direction open and no system exists, ask the user.

## UI copy

Mandatory in every design and review.

- Start with minimal text. Use clear controls and visual hierarchy so obvious actions need no explanation.
- Never add text to fill space. Skip decorative labels, redundant subtitles and marketing filler.
- Preserve required content, visible labels, accessible names, input constraints, consequences and error recovery steps.
- Review each state in context. Remove wording if users can understand and complete the task just as easily without it. In read-only reviews, flag it instead.

## Interface rules

| Area | Rule |
| --- | --- |
| Semantics | Native elements first; ARIA only to fill gaps, with its keyboard behavior ([APG](references/apg/read-me-first-practice.html)) |
| Names | Every control has an accessible name; icon-only buttons need `aria-label` |
| Contrast | WCAG 2 ratios decide: 4.5:1 text, 3:1 large text and UI parts; APCA is advice only |
| Focus | Visible `:focus-visible` on every control, never hidden by sticky elements |
| Targets | At least 24×24 CSS px; aim for 44 px on touch |
| Motion | Honor `prefers-reduced-motion`; never `transition: all` |
| Layout | Works at 320 px wide and at 200% zoom; no layout shift from images or fonts |
| Forms | Visible labels, errors next to the field, never block paste or zoom |
| Honesty | No dark patterns: no hidden costs, fake urgency, or preselected upsells |

Full rule set: [Vercel Web Interface Guidelines](references/vercel/web-interface-guidelines.md).
Spacing, targets, and contrast details: [design notes](references/notes/design-foundations.md).

## React

- Keep render pure: no side effects, no mutation of props, state, or values used in render.
- Derive values during render; don't sync them into state through an effect.
- Put interaction logic in event handlers; use effects only to sync with outside systems.
- Use the repo's data library, such as TanStack Query, instead of fetching in effects.
- Call hooks only at the top level; define components at module level.
- With the React Compiler, add `useMemo` or `useCallback` only as measured escape hatches.
- In Next.js, put `'use client'` on interactive leaves and pass only serializable props they use.

## TypeScript

- Follow the [Google TypeScript Style Guide](references/google/tsguide.md) where the repo has no rule.
- Overrides: default exports where a framework requires them (Next.js pages, Storybook meta, Astro).
- Overrides: `@ts-expect-error` with a reason is allowed; `@ts-ignore` is not.
- Use `unknown`, not `any`, and parse external data at the boundary, for example with zod.
- Enable `strict`, `noUncheckedIndexedAccess`, and `exactOptionalPropertyTypes` in new projects.

## Styling

- Use complete Tailwind class names; map variants through an object of full strings.
- One utility per CSS property per element; merge prop classes with `tailwind-merge`.
- Reuse through components; add `@theme` tokens only when they should create utilities.

Details: [Tailwind notes](references/notes/tailwind.md).

## Tests

- Query by role, then label, then text; test IDs last ([Testing Library](references/testing-library/queries-about.mdx)).
- In Playwright, use user-facing locators and web-first assertions such as `await expect(x).toBeVisible()`.
- Test behavior a user sees; mock third-party services at the network layer.

## Lint config

Recommend, never change unasked:

- typescript-eslint `strict-type-checked`, react-hooks `recommended`, jsx-a11y, Testing Library or Playwright plugins.
- Prettier with `prettier-plugin-tailwindcss`; Biome or oxlint only if the repo uses one.

## Verify

For every UI change, start the app.

1. Check each changed page. Set `capture_dir` to a fresh private temporary directory outside the repository per run.

   ```sh
   node <skill-dir>/scripts/ui-check.mjs --out "$capture_dir" http://localhost:5173/settings
   ```

2. Fix violations and rerun until exit 0.
3. Inspect every screenshot against the plan for overlap, clipping and broken states.
4. Check alt text, labels, link text and heading order manually.
5. Review [UI copy](#ui-copy) manually, even when axe passes.
6. Run tests, type checks and lint. Preserve behavior.

| Exit | Meaning |
| --- | --- |
| 0 | No axe or focus violations |
| 1 | Violations on stdout and in `report.json`; fix and rerun |
| 2 | Setup failed; stderr names the fix; never skip the check |

First run needs npm to cache pinned Playwright and axe.
It uses Chrome, Edge, or `npx playwright@1.66.0 install chromium`; agent sandboxes may block launch.
Rings over 16 px outside a control count as missing; it says when it stops at 50 tab stops.

Report exit code, remaining violations, screenshots viewed and unavailable checks.

## References

Use the [reference index](references/index.md#use) to load only the sources for the task at hand.
