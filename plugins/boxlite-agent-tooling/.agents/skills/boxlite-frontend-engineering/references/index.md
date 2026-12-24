# Frontend reference sources

## TL;DR

Sources with permissive licenses are copied whole with their notices; others are summarized in our own words under `notes/` with links.

## Use

Load only the sources for the task. Repository conventions and supported runtimes override upstream guidance.

| Task area | Read |
| --- | --- |
| Visual direction and UI copy | [Anthropic frontend-design](anthropic/frontend-design.md) |
| Interaction and accessibility | [Vercel guidelines](vercel/web-interface-guidelines.md), [APG keyboard](apg/keyboard-interface-practice.html) |
| React | [Rules of React](react/rules-index.md), [effects](react/you-might-not-need-an-effect.md), [performance](notes/react-performance.md) |
| TypeScript and JavaScript | [Google TS guide](google/tsguide.md), [Airbnb JS guide](airbnb/javascript.md) (pre-hooks; JS only) |
| Tests | [Testing Library](testing-library/guiding-principles.mdx), [Playwright](playwright/best-practices-js.md) |
| Performance | [Core Web Vitals notes](notes/web-vitals.md) |

Copied files keep their upstream bytes; some are renamed so hosts don't load them as skills or instructions.
Relative links keep their upstream meaning; follow them from the pinned source links below.

## Copies and attribution

Retrieved 2026-12-13; each upstream work keeps its own terms, separate from the repository's MIT license.

| Source and authors | Local files | Terms |
| --- | --- | --- |
| Vercel, Web Interface Guidelines | [Guidelines](vercel/web-interface-guidelines.md) | [MIT](vercel/LICENSE) |
| Anthropic, frontend-design skill | [Skill text](anthropic/frontend-design.md) | [Apache 2.0](anthropic/LICENSE.txt) |
| Google, TypeScript Style Guide | [Guide](google/tsguide.md) | [CC BY 3.0](google/LICENSE) |
| Meta and react.dev contributors | [Rules](react/rules-index.md) and five more pages in `react/` | [CC BY 4.0](react/LICENSE-DOCS.md) |
| Testing Library contributors | [Principles](testing-library/guiding-principles.mdx), [queries](testing-library/queries-about.mdx) | [MIT](testing-library/LICENSE) |
| Microsoft, Playwright | [Best practices](playwright/best-practices-js.md) | [Apache 2.0](playwright/LICENSE) |
| W3C, ARIA Authoring Practices | [Read me first](apg/read-me-first-practice.html), [keyboard](apg/keyboard-interface-practice.html) | [W3C license](apg/LICENSE.md) |
| Airbnb, JavaScript Style Guide | [Guide](airbnb/javascript.md) | [MIT](airbnb/LICENSE.md) |

[sources.json](sources.json) records each file's upstream path, revision, size, and SHA-256.

| Upstream | Pinned source |
| --- | --- |
| Vercel | [434b7f9](https://github.com/vercel-labs/web-interface-guidelines/tree/434b7f91364665f2f733b310ec54809bf8f37937) |
| Anthropic | [c82f95b](https://github.com/anthropics/skills/tree/c82f95bc9d46711013adb11f692bcd915f559ce0/skills/frontend-design) |
| Google | [6bd108a](https://github.com/google/styleguide/blob/6bd108a865999fd4b3233d4b2879e4832cac0ee9/tsguide.md) |
| react.dev | [3d9862b](https://github.com/reactjs/react.dev/tree/3d9862bce9612a3aefb110d6e1f623e907e8bce2/src/content) |
| Testing Library | [bd2a984](https://github.com/testing-library/testing-library-docs/tree/bd2a98494ef62ec1977fbbc562dd630415720184/docs) |
| Playwright | [dcbcc87](https://github.com/microsoft/playwright/blob/dcbcc870499b8c4f05da35d9a52cc9c930cc5b7a/docs/src/best-practices-js.md) |
| APG | [58ad827](https://github.com/w3c/aria-practices/tree/58ad8278dcda846ba4c47781a0886cab6392ddad/content/practices) |
| Airbnb | [8ed1924](https://github.com/airbnb/javascript/blob/8ed19247bef145e3cc41b24a02dd1fe6d9b5e681/README.md) |

## Own-words notes

These sources have no open license or no current copyable file, so the notes restate their ideas and link them.

| Note | Sources |
| --- | --- |
| [Tailwind](notes/tailwind.md) | Tailwind CSS v4 docs |
| [React performance](notes/react-performance.md) | Vercel react-best-practices skill |
| [Design foundations](notes/design-foundations.md) | Atlassian spacing, Apple HIG, APCA, WCAG 2.2 |
| [Core Web Vitals](notes/web-vitals.md) | web.dev Web Vitals |

## Refresh

1. Pick a new upstream revision and download each file from the raw URL in `sources.json`.
2. Update revision, size, and SHA-256 there and the pinned links above.
3. Re-read the notes' sources and update the notes in our own words.
4. Run `make test:plugin TEST_FILTER=boxlite-frontend-engineering`.
