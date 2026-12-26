## TL;DR

Use industry guidance to compare designs, then test the promise BoxLite makes to its own callers.

## How to weigh the evidence

Reviewed 26 December 2026 against [BoxLite `9f16ea5`](https://github.com/boxlite-ai/boxlite/tree/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7). Recheck the version and deployment you are reviewing.

Distinguish protocol requirements from language conventions and project choices. A peer implementation shows what worked under its constraints.

## What should the user have to know?

[Research with 24 API practitioners across seven companies](https://research.google/pubs/api-designers-in-the-field-design-practices-and-challenges-for-creating-usable-apis/) found that deciding which use cases matter is difficult. Start with a real caller or reported need. Label a hypothetical scenario as such.

[Azure SDK design principles](https://azure.github.io/azure-sdk/general_introduction.html#design-principles) favor predictable defaults and gradually introducing advanced concepts. Use each language’s conventions and keep the same user-visible outcome. BoxLite derives [memory headroom](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/runtime/options.rs#L789-L810) but exposes [`max_cpus`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/runtime/options.rs#L402-L410) for callers who need a CPU ceiling.

[Google AIP-140](https://google.aip.dev/140#uniformity) and [AIP-141](https://google.aip.dev/141#guidance) support consistent terms and explicit units. Keep [`memory_mib`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/litebox/resize.rs#L19-L35) an absolute total across create and resize. Check both the unit and whether the value is a total or an increment.

## When does a new method earn its place?

[Google AIP-136](https://google.aip.dev/136#guidance) favors standard operations when their semantics fit. Creating a Box from a checkpoint fits `create`. Giving an existing Box different contents would be a separate decision.

[Python subprocess](https://docs.python.org/3/library/subprocess.html#using-the-subprocess-module) distinguishes waiting for a result from managing a process. [Daytona sessions](https://www.daytona.io/docs/en/process-code-execution/#session-operations) also give long-running work a separate lifecycle. Adopt that distinction where callers own a live handle.

BoxLite’s [Rust return types](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/litebox/mod.rs#L171-L179) justify two methods even though [REST](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/openapi/box.openapi.yaml#L4873-L4880) uses one route.

The [Python tests](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/python/tests/test_exec_stdin_eof.py#L8-L47) illustrate the difference. One-shot `wc -c` receives EOF and reports zero. Streaming callers can write `hello`, close stdin and receive five.

## How can an optional change break callers?

[Google AIP-180](https://google.aip.dev/180#guidance) separates source, wire and semantic compatibility. Check each independently. Use these examples to plan tests for proposed changes.

| Risk | Industry evidence | BoxLite check |
| --- | --- | --- |
| Rust source | [Cargo SemVer](https://doc.rust-lang.org/cargo/reference/semver.html#struct-add-public-field-when-no-private) explains why adding a public field can break exhaustive struct literals. | Compile a downstream literal listing all fields of [`ResizeOptions`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/litebox/resize.rs#L19-L35). An added `Option<T>` field would still break that literal. |
| Go source | [Go’s compatibility guide](https://go.dev/blog/module-compatibility#adding-to-a-function) shows how a new variadic argument breaks typed function assignments. | [`Runtime.Create`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/go/runtime.go#L187-L196) already takes options. Prefer extending those when the task fits. Check a typed method value as well as direct calls. |
| Wire | [Protobuf field presence](https://protobuf.dev/programming-guides/field_presence/#semantic-differences) explains when serialization loses explicit defaults. | Round-trip [SSH `enable`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/shared/proto/boxlite/v1/service.proto#L357-L366). Omission keeps the switch unchanged. Explicit false stops SSH and preserves credentials. |
| Behavior | [AIP-180’s pagination example](https://google.aip.dev/180#guidance) shows how an old client can silently receive fewer results. | When changing a list, run an old client with more than one page. Check completeness, duplicates and [repeated tokens](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/cli/tests/checkpoint.rs#L443-L480). |

## What may be retried?

[RFC 9110 §9.2.2](https://www.rfc-editor.org/rfc/rfc9110.html#section-9.2.2) cautions against automatically retrying non-idempotent requests unless repetition is safe or the original request demonstrably had no effect. [Amazon EC2](https://docs.aws.amazon.com/ec2/latest/devguide/ec2-api-idempotency.html) illustrates why scope matters. The same token can launch another instance in a different Availability Zone under zonal idempotency.

- For [hosted BoxLite writes](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/openapi/box.openapi.yaml#L2951-L2966), check that the deployment advertises the operation. A replay needs a retained record for the same caller, key and business input. [Agent keys](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/openapi/box.openapi.yaml#L2939-L2948) follow the adapter’s contract.
- For [`idempotency_outcome_unknown`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/docs/reference/errors.md#L30-L37), keep the original key and inspect the resource. A new key could duplicate the effect. Check dispatch counts separately from HTTP request counts.
- [RFC 9457 §3.1.4](https://www.rfc-editor.org/rfc/rfc9457.html#section-3.1.4) separates human explanations from machine-readable data. Apply the principle to [BoxLite’s own error schema](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/openapi/box.openapi.yaml#L3753-L3777). Branch on stable codes, preserve `boxId`, and give a useful next action without parsing prose.

## What do scripts and Console users rely on?

The [Console quickstart](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/dashboard/src/lib/quickstart/templates/cli.sh#L7-L11) captures all of `boxlite create` stdout in `box_id`. Adding a success banner would change that variable. Preserve the [ID-only output](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/cli/tests/create.rs#L5-L27) and test diagnostics separately.

Before displaying an organization, verify that the response identifies it. A [routing prefix](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/openapi/box.openapi.yaml#L47-L63) may encode a region or workspace. Treat it as opaque.

| Surface | Practice | Check |
| --- | --- | --- |
| CLI | [CLI Guidelines](https://clig.dev/#the-basics) separate data, diagnostics and exit status. [Git porcelain](https://git-scm.com/docs/git-status#_porcelain_format_version_1) provides a stable script format. | Parse all of [checkpoint list JSON](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/cli/tests/checkpoint.rs#L296-L308) as one document. Parse [streaming app logs](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/docs/reference/cli/app.md#L147-L149) one record per line. |
| Console navigation | [Vercel’s interaction guidance](https://vercel.com/design/guidelines#interactions) recommends putting shareable view state in the URL. | [Reload and Back](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/dashboard/scripts/quality.mjs#L387-L410) restore the selection without launching a shell. A [failed background refresh](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/dashboard/src/pages/Boxes.test.tsx#L467-L500) preserves an existing terminal while disabling stale actions. |
| Keyboard and status | [WCAG 2.2 SC 4.1.3](https://www.w3.org/TR/WCAG22/#status-messages) covers status messages that assistive technology can present without focus. [WAI keyboard guidance](https://www.w3.org/WAI/ARIA/apg/practices/keyboard-interface/#discernibleandpredictablekeyboardfocus) covers predictable focus. | Check the [loading and retry states](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/dashboard/src/components/BoxTable/BoxInspector.tsx#L101-L115). Delay a refresh, move to Search and confirm the [old control cannot reclaim focus](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/dashboard/scripts/tests/box-focus.mjs#L88-L139). |
