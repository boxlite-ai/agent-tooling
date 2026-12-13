---
name: boxlite-frontend-engineering
description: Design, build, and check React, TypeScript, and Tailwind web UI with a required axe check.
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
3. List every state: empty, loading, error, success, and long or missing content.
4. Compare the plan with generic defaults in the [Anthropic guide](references/anthropic/frontend-design.md); change what any page would get.
5. When the brief leaves the visual direction open and no system exists, ask the user.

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

Run on every UI change with the app running.

1. Run the check on each changed page:

   ```sh
   node <skill-dir>/scripts/ui-check.mjs http://localhost:5173/settings
   ```

2. Fix every violation and rerun until it exits 0.
3. Open each screenshot in `.ui-check/`; check it with the plan for overlap, clipping, and broken states.
4. Review what axe can't judge: alt text, labels, link text, heading order.
5. Run the repo's tests, type check, and lint; fixes mustn't break behavior.

| Exit | Meaning |
| --- | --- |
| 0 | No axe or focus violations |
| 1 | Violations on stdout and in `report.json`; fix and rerun |
| 2 | Setup failed; stderr names the fix; never skip the check |

The first run installs pinned Playwright and axe into a user cache and needs npm access.
It uses Chrome, Edge, or `npx playwright@1.66.0 install chromium`; agent sandboxes may block launch.
Rings over 16 px outside a control count as missing; it says when it stops at 50 tab stops.

Report the exit code, remaining violations, screenshots viewed, and checks that couldn't run.

## References

Copied sources, licenses, revisions, and hashes: [reference index](references/index.md).
Load a reference only when the task needs its area.

| Task area | Read |
| --- | --- |
| Visual direction | [Anthropic frontend-design](references/anthropic/frontend-design.md) |
| Interaction and accessibility | [Vercel guidelines](references/vercel/web-interface-guidelines.md), [APG keyboard](references/apg/keyboard-interface-practice.html) |
| React | [Rules of React](references/react/rules-index.md), [effects](references/react/you-might-not-need-an-effect.md), [performance](references/notes/react-performance.md) |
| TypeScript and JavaScript | [Google TS guide](references/google/tsguide.md), [Airbnb JS guide](references/airbnb/javascript.md) (pre-hooks; JS only) |
| Tests | [Testing Library](references/testing-library/guiding-principles.mdx), [Playwright](references/playwright/best-practices-js.md) |
| Performance | [Core Web Vitals notes](references/notes/web-vitals.md) |
