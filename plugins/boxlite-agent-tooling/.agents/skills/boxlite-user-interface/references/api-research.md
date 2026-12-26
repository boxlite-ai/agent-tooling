## TL;DR

Establish the relevant industry practice, its limits and its fit for BoxLite before writing a proposed API.

## Investigate the exact decision

Start with the user task and a failure case in plain language. Record the existing contract and any fixed user requirements. Identify the unknowns that could change the design.

| Evidence | What to inspect | What to extract |
| --- | --- | --- |
| BoxLite | Actual callers, exports, wrappers, schemas, tests, issues, reviews, reverts and migrations | Who depends on what, how it fails, which behavior must survive |
| Standards | Relevant specifications, language guidelines and dependency documentation at the versions in use | Binding requirements, defaults, extension points and version limits |
| Comparable products | Active, independently implemented systems serving the same task under similar constraints | Public usage, internal mechanism, behavior at boundaries and implementation cost |
| Counterevidence | Failure reports, breaking changes, rejected proposals, alternative approaches and applicable research papers | Where a common approach breaks and what each alternative costs |

For shared operations, [trace both paths](local-cloud.md#trace-both-paths-before-design) before choosing the contract. Record local and Cloud behavior side by side for equivalent inputs in [each SDK](sdk-parity.md#establish-the-contract-before-choosing-signatures). Check language guidelines and how comparable libraries expose the same operation.

Distinguish a change in how callers write the code from a change in what it does. Distinguish documented limits, observed differences and missing evidence. Investigate how comparable systems keep implementations aligned and where their guarantees break down.

Search by the problem and by competing approaches. Follow citations in both directions and look for later corrections. Keep private details out of searches and respect offline constraints.

For BoxLite repository work, apply the current `boxlite-research` and `boxlite-design-doc` instructions when available. Complete their search coverage, separate research log and audit requirements at the applicable stages. This skill does not authorize publishing or implementation.

## Compare how implementations work

Trace the same normal and failure scenarios through multiple independent implementations where available. Inspect the call and result, then follow the implementation into tests, documentation or issue history that explains its behavior.

- Check who owns state, when side effects begin and what an interrupted caller can observe.
- Compare defaults, limits, errors, retry safety and compatibility across relevant runtimes and client versions.
- Cite primary evidence next to each finding. Prefer versioned documentation, specification sections and commit-pinned source or tests. Label documented promises, observed behavior and inference separately.
- Distinguish independent evidence from wrappers around the same backend. Treat popularity and vendor claims as leads. A documented feature alone cannot establish best practice.

## Decide when the evidence is sufficient

Write down findings before sketching the API. Present them ahead of the proposal in the response or design document. Keep raw query logs separate.

| Existing approach and sources | Normal and failure behavior | Trade-off or counterexample | Fit for BoxLite |
| --- | --- | --- | --- |
| Identify the mechanism and link primary evidence | State what a caller observes and why | Identify the constraint that makes it work or fail | Adopt, adapt or reject with a local reason |

Continue until further searches add no decision-changing evidence. Check that the viable approaches, counterevidence, compatibility risks and deciding constraint are supported. If no industry consensus emerges, say so and reason from the evidence.

If no comparable approach is documented, replace the table with a short account of the search and its limits. Use an analogy only where its assumptions hold.

If an unknown could reverse the choice, pursue it before designing. If blocked, report the gap, its impact and the next check. Defer only the decisions that depend on the missing evidence.

## Example · Recover a command after a disconnect

The user wants to recover a command result after a disconnect. The command may already have changed files. An unchanged CLI invocation can still produce a second side effect.

```text
Client submits command → server accepts → command writes a file → reply is lost
```

Before designing, investigate three questions.

1. What evidence distinguishes a request that never reached the server from one that lost its reply?
2. Which systems reconnect to an existing execution, replay an identified request or submit new work? Compare identity, retention and recovery after expiry.
3. Where do BoxLite’s local and hosted paths record identity, and what do the tests prove about the number of executions?

The [retry references](industry-practice.md#what-may-be-retried) and [execution review](reviews.md#what-could-go-wrong-across-versions) provide leads. Check current implementation evidence before choosing a policy.
