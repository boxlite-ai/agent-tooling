---
name: boxlite-user-interface
description: Research and review BoxLite APIs for parity across idiomatic SDKs, local runtimes and Cloud.
---

## TL;DR

Research the problem before designing a BoxLite API, then define one behavior across idiomatic SDKs, local BoxLite and Cloud.

## 1. Frame the problem without designing the API

Review observable REST, SDK, CLI and Console behavior even when signatures stay unchanged. Identify the caller, current behavior, desired outcome and a consequential failure. Trace the same operation through [all public SDKs](references/sdk-parity.md) and [local and Cloud implementations](references/local-cloud.md), even if only one binding or backend changes.

Treat a suggested signature or endpoint as a hypothesis unless the user explicitly requires it. Defer new names, call examples, schemas, flags and defaults until the research is complete.

## 2. Research before design

Follow the [API research procedure](references/api-research.md) for every new or changed API, including redesigns proposed during review. Complete it before drafting alternatives or asking for a design choice.

- Investigate current BoxLite callers, past proposals, rejected approaches and regressions. Compare current behavior, language conventions and declared capabilities for every SDK and runtime.
- Research applicable standards and multiple mature implementations of the same task. Inspect source, tests, failures and version history. Look for evidence against the obvious approach.
- Record a **Research findings** section first. Compare mechanisms, trade-offs, counterexamples and local constraints with direct citations. State what to adopt, adapt or reject and why.

[Prior reviews](references/reviews.md) and [industry examples](references/industry-practice.md) are starting points. They cannot substitute for fresh, feature-specific research.

Resolve gaps that could change the decision before designing. If blocked, report the missing evidence and its impact.

## 3. Design from the findings

Compare keeping the current contract, simplifying or extending it, and adding an operation where relevant. Show the smallest realistic usage example. Tie each consequential choice to the findings.

**Define one contract across SDKs, local BoxLite and Cloud.** Equivalent inputs and state require matching defaults, validation, results, error categories, lifecycle, recovery and side effects. Share policy code where practical.

Treat unexplained differences as drift. Document and test genuine capability limits. Never silently ignore options or change their meaning.

**Keep each SDK idiomatic.** Show how each language expresses the same choice, receives the result and handles failure. Preserve existing calls, naming, types, async models and ownership conventions.

Flag any information or control a binding loses.

- **Who can choose the value?** Derive implementation details, expose policy choices and group rare tuning under advanced options. For memory resize, callers choose a total in MiB and BoxLite computes headroom.
- **Does the task need another verb?** Reuse operations when the effects fit, allowing separate methods for distinct lifetimes. Rust’s `exec` and `exec_sync` share a route on the REST backend.
- **Does the name predict the effect?** Preserve product vocabulary, direction and units across SDKs while following each language’s conventions.
- **What happens when omitted?** Check omission, explicit defaults, zero, false and null. In ordinary REST creation, omitted `auto_delete` preserves server defaults while zero keeps the Box after stop.
- **Can callers recover?** Distinguish pending, partial, failed and unknown outcomes. Preserve useful output, stable error codes and resource IDs, and explain whether retrying could repeat an action.

### Example · Create from a checkpoint

[Google AIP-136](https://google.aip.dev/136#guidance) favors existing operations when their meaning fits. [BoxLite’s earlier import proposal and final implementation](references/reviews.md#which-verb-should-the-user-reach-for) illustrate why. The user creates a new Box, and the checkpoint supplies its saved settings.

This example assumes a REST service with `checkpoints_enabled` and an empty routing prefix. The local SDK returns `Unsupported` for this operation.

```text
boxlite --url https://api.example.com create --checkpoint base --name worker
    → POST /v1/boxes  {"checkpoint_id":"base","name":"worker"}
    → CLI prints the new Box ID
```

Only `--name` may accompany `--checkpoint` among creation flags. Reject even `--auto-delete 0` before sending a request. Silently dropping it could leave a deletion timer active.

## 4. Verify the contract

Compare the same input before and after the change. Run [one shared set of scenarios](references/sdk-parity.md#run-shared-scenarios-through-each-public-sdk) through Rust, Python async and sync, Node.js/TypeScript, Go, C and any other public SDK. Check each against the contract before comparing outcomes.

| Contract | What to verify |
| --- | --- |
| Source | Compile or run an unchanged external caller. An optional field can break a Rust struct literal. |
| Wire | Compare actual SDK requests to a local server. Check method, path, query, headers, body, responses and request counts for omitted and explicit inputs. |
| SDK parity | Check each SDK’s public types and errors before comparing results and final state across languages. |
| Runtime parity | Compare native and deployed Cloud for each SDK. Test documented refusals. Mark missing runs unverified, even if local REST passes. |
| Behavior | Check success, refusal and side effects. Verify stdout, stderr and exit status for CLI scripts, and focus, feedback, reload and Back for Console. |

For designs, include migration and a [shared test plan](references/local-cloud.md#prevent-drift-in-tests). For read-only reviews, report the affected call, consequence, source location and smallest remedy. Distinguish executed checks from proposed tests.
