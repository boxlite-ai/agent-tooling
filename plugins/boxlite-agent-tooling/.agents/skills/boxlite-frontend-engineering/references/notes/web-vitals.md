# Core Web Vitals notes

Our own summary; the only copyable web.dev source file predates INP.

| Metric | Measures | Good |
| --- | --- | --- |
| LCP | Loading | 2.5 s or less |
| INP | Response to input | 200 ms or less |
| CLS | Layout stability | 0.1 or less |

- Judge each at the 75th percentile of page loads, mobile and desktop apart.
- These are field metrics; a local run only hints at them, so report lab numbers as estimates.
- Reserve space for images and embeds so content doesn't shift as they load.

Source: [web.dev, Web Vitals](https://web.dev/articles/vitals).
