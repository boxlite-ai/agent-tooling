## TL;DR

For a shared operation, changing the runtime connection should be enough. Define the expected behavior once and run the same caller scenarios against native BoxLite and deployed Cloud.

## Trace both paths before design

Start with the same public call. Match client versions, permissions, capabilities, inputs and initial state.

Follow each option to the code that acts on it. Trace the result and error back to the caller. Check where a default is applied twice, an explicit value disappears or a retry repeats an effect.

| Path | What it can establish |
| --- | --- |
| Native SDK → local runtime → VM | Local behavior. [Native integration tests](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/e2e/README.md#L38-L42) bypass the API and Runner. |
| SDK → recording server or mock | What the client sends and how it handles simulated replies. |
| SDK → [`boxlite serve`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/cli/src/commands/serve/README.md#L25-L45) | REST translation over the local runtime. |
| SDK → [API → Runner → VM](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/e2e/README.md#L3-L13) | Behavior of the stack exercised. Distinguish a local stack from a [deployed Cloud stage](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/.github/workflows/e2e-cloud.yml#L1-L26). |

Record existing differences in the research findings. Check the published promise, real callers, tests and review history before choosing the intended behavior.

Treat unexplained differences as drift. If correcting one would break existing callers, surface the compatibility decision and migration.

## Define the shared contract

For each scenario specify the input, preconditions, expected return or public error, final state and externally visible effects. Include relevant defaults, validation, limits, ordering, stream completion, cancellation, timeouts and retry safety. Separate transport failures such as a lost reply from the outcome of the operation.

Keep policy in shared code where practical. Let adapters handle transport, authentication and environment setup. When implementations must be independent, maintain one authoritative contract and shared test cases.

Declare capability limits before running tests. Give the reason, discovery mechanism, affected versions and precise refusal. A missing capability must never silently change the request.

Test both advertised support and the documented refusal before side effects. Treat an unexpected `Unsupported` as a failure.

For example, [creating a Box from a managed checkpoint](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/openapi/box.openapi.yaml#L417-L425) requires a capable REST service. Local SDKs return `Unsupported`. The [sync execution test](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/rest/litebox.rs#L4567-L4599) illustrates how to check both the error and zero execution requests.

## Prevent drift in tests

1. Parameterize setup and cleanup so each SDK keeps the call and expectations identical across runtimes. Across SDKs use [idiomatic calls with shared expectations](sdk-parity.md#run-shared-scenarios-through-each-public-sdk). BoxLite’s [native and hosted fixtures](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/tests/agents_codex.rs#L78-L153) reuse [one exercise function](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/tests/agents_codex.rs#L210-L244).
2. Check each result against the contract, then compare the two outcomes. Both implementations could agree on the same bug. Allow generated IDs or timestamps to vary while checking identity relationships and promised ordering.
3. Run the same cases in both CI paths when the shared API or either backend changes. Retain a regression case for every confirmed mismatch. Avoid separate snapshots or backend branches that accept different results for the same promise.
4. Report each case with expected outcome, local result, Cloud result, client version, stage and deployed revision where known. Include the test command or run link. Mark skipped or unavailable paths **unverified** and explain which proof is missing.

Use an authorized test stage. A successful local run cannot certify deployed behavior.

For a retry that promises one creation, lose the reply after admission and retry with the same request identity. Count client attempts separately from accepted work.

Inspect dispatch records where available and list the resulting resources independently. Assert one Box and match its ID to the retry result.

## Worked example · Protect an existing host file

At this revision, [`LiteBox::copy_out`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/litebox/mod.rs#L246-L256) forwards [copy options](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/litebox/copy.rs#L17-L31). The [native implementation](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/litebox/box_impl.rs#L1454-L1463) passes the overwrite choice to extraction. The [REST client](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/rest/litebox.rs#L571-L593) forces `true`.

This is a source-level drift risk in client-side extraction. Recheck the target revision before reporting a live failure.

The [existing test](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/tests/copy.rs#L565-L587) checks for an error. Strengthen it by checking the [specific conflict](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/shared/src/tar.rs#L743-L759) and reading back the host file. Use an isolated destination per case and a guest file containing `new`.

| Initial host file | Overwrite choice | Expected on both backends | Final host bytes |
| --- | --- | --- | --- |
| Absent | `no_overwrite()` | Success | `new` |
| `original` | `no_overwrite()` | `AlreadyExists` | `original` |
| `original` | Default options | Success | `new` |
| `original` | Explicit `true` | Success | `new` |

These are proposed checks. An unrelated network error would satisfy a generic error assertion. Readback also catches a write followed by an error.

## Industry precedents

- [Go Cloud’s driver harness](https://pkg.go.dev/gocloud.dev/blob/drivertest#RunConformanceTests) separates provider setup from reusable conformance tests. Rust’s `object_store` runs `put_get_delete_list` for both [local files](https://docs.rs/object_store/0.14.3/src/object_store/local.rs.html#1545) and [S3](https://docs.rs/object_store/0.14.3/src/object_store/aws/mod.rs.html#1601). Reuse the assertions and record which backing service actually ran.
- [Kubernetes Gateway API](https://gateway-api.sigs.k8s.io/docs/conformance/levels/) distinguishes core behavior and claimed extensions. Apply that distinction to documented capabilities so a skipped case cannot hide drift.
