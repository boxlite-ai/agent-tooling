# Design foundation notes

Our own summary of guidance whose text we may not copy; numbers are facts from each source.

## Spacing

- Pick one base unit, usually 4 or 8 px, and take every gap from a short scale of its multiples.
- Space related items closer than unrelated ones; distance signals grouping.
- Atlassian uses an 8 px base with a 0–80 px scale.

Source: [Atlassian spacing](https://atlassian.design/foundations/spacing).

## Targets and motion

- Apple sets 44×44 pt as the minimum touch control on iOS and iPadOS.
- WCAG 2.2 sets 24×24 CSS px as the web minimum (2.5.8); aim for 44 px on touch screens.
- When the user asks for reduced motion, cut automatic and repeating animation such as zoom and scale.

Source: [Apple HIG, Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility).

## Contrast

- WCAG 2 ratios decide pass or fail: 4.5:1 for text, 3:1 for large text and UI parts.
- APCA is a proposed perceptual method; use its levels only as advice, since WCAG 3 has not adopted it.
- APCA's simple levels: Lc 90 preferred body, Lc 75 minimum body, Lc 60 other text, Lc 45 headlines.
- APCA's code license limits reuse, so this skill ships no implementation.

Sources: [WCAG 2.2](https://www.w3.org/TR/WCAG22/), [APCA](https://git.apcacontrast.com/documentation/APCA_in_a_Nutshell).
