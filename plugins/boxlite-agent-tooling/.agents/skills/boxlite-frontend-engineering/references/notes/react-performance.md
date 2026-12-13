# React performance notes

Our own summary of the ideas in Vercel's react-best-practices skill, which ships no license file.
Install that skill alongside this one for its full rule set and examples.

## Highest impact

- Start independent async work together and await it late; sequential awaits create waterfalls.
- Import modules directly instead of through barrel files, and load heavy or optional code on demand.
- Load analytics and other third-party scripts after the page is interactive.

## Server rendering

- Check authorization inside every server action, as for an API route.
- Send client components only the fields they render.
- Keep request data out of module-level mutable state.

## Re-renders

- Derive values during render; don't copy them into state through an effect.
- Define components at module level, never inside another component.
- Mark non-urgent updates with `startTransition` or `useDeferredValue` to keep input responsive.

Source: [react-best-practices](https://github.com/vercel-labs/agent-skills/tree/main/skills/react-best-practices), read on 2026-12-13.
