## TL;DR

These BoxLite reviews show how to remove unnecessary choices while preserving control over real consequences.

## How to use these cases

The links pair review discussions with the [source snapshot](https://github.com/boxlite-ai/boxlite/tree/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7) and selected tests. Check the target revision before copying an example.

## Is it public?

| What changed | How to classify it |
| --- | --- |
| Python closes stdin in one-shot execution | Public behavior. [SimpleBox](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/python/boxlite/simplebox.py#L413-L420) closes input so `wc -c` finishes with zero. The [streaming test](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/python/tests/test_exec_stdin_eof.py#L8-L47) sends `hello` and expects five. |
| Go adds exported methods behind `boxlite_runner` | Internal to the Runner build. The [build tag](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/go/agents_runner.go#L1-L18) and [ordinary SDK test](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/go/agents_public_test.go#L13-L24) establish who can call them. |
| A legal or contributor policy file changes | Check [approval rules](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/CONTRIBUTING.md#L174-L193) separately. The `user-interface` team also reviews some policy files. Behavior can change outside the listed entry points. |

## What belongs in a public option?

| Review question | Decision in the code |
| --- | --- |
| [#3420 · How would users choose a ceiling?](https://github.com/boxlite-ai/boxlite/pull/3420#discussion_r4977181912) | On supported Linux x86_64 Boxes using the Native engine, users set `memory_mib`. A 512 MiB boot currently gives a [4096 MiB ceiling](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/runtime/options.rs#L4192-L4217). [Requested and completed totals](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/litebox/state.rs#L210-L226) remain distinct. |
| [#266 · Who needs to tune it?](https://github.com/boxlite-ai/boxlite/pull/266#discussion_r2852147123) | Most callers can rely on defaults. Callers can tune checks through [`advanced.health_check`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/runtime/advanced_options.rs#L786-L795) using `HealthCheckOptions`. |
| [#646 · Does the helper need to be public?](https://github.com/boxlite-ai/boxlite/pull/646#discussion_r3727276478) | Callers choose `advanced.privileged`. The [host resolves the settings](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/runtime/advanced_options.rs#L1006-L1031) and [rejects conflicting overrides](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/runtime/options.rs#L2954-L2982). |
| [#2732 · Does the caller care which provider we use?](https://github.com/boxlite-ai/boxlite/pull/2732#discussion_r4691129116) | Cloud volumes use [`standard` or `performance`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/openapi/box.openapi.yaml#L4446-L4465). Explicit placement is possible for performance volumes. Supplying `instance` alone [fails before saving](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/api/src/box/services/volume.service.spec.ts#L476-L483). |

## Which verb should the user reach for?

The [#2403 review](https://github.com/boxlite-ai/boxlite/pull/2403#discussion_r4512961403) suggested reusing import. [#2575](https://github.com/boxlite-ai/boxlite/pull/2575) later made a checkpoint another source for `create`. The [CLI guide](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/cli/README.md#L184-L223) distinguishes creating a Box from managing a checkpoint.

| Caller | Create a Box from the same ready checkpoint |
| --- | --- |
| [Python](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/python/tests/test_checkpoint_handle.py#L164-L195) | `await runtime.create(boxlite.BoxOptions(checkpoint="checkpoint-1"), name="worker")` |
| [Node.js](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/node/tests/checkpoints.integration.test.ts#L129-L167) | `await runtime.create({ checkpoint: "checkpoint-1" }, "worker")` |
| [Go](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/go/checkpoints_test.go#L98-L136) | `runtime.Create(ctx, "", boxlite.WithCheckpoint("checkpoint-1"), boxlite.WithName("worker"))` |
| [REST](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/openapi/box.openapi.yaml#L417-L425) | `POST /v1/boxes` with `{"checkpoint_id":"checkpoint-1","name":"worker"}` |

The [CLI](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/cli/tests/checkpoint.rs#L242-L257) prints the Box ID. Its [parser](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/cli/src/commands/create.rs#L153-L180) rejects explicit defaults. The [cloud service](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/api/src/box/services/checkpoint.service.ts#L325-L338) captures the source Box’s deletion policy, so ignoring an override could surprise the user.

If an unnamed create times out after admission, look up the returned [`boxId`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/openapi/box.openapi.yaml#L417-L425) before retrying. The [failure test](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/rest/runtime.rs#L1128-L1150) verifies the ID survives in the error and only one request was sent.

## How should it be named?

In [#1958](https://github.com/boxlite-ai/boxlite/pull/1958#discussion_r4290845171), `move_tag` suggested a registry mutation. [`create_alias` and `delete_alias`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/runtime/images.rs#L270-L296) make the catalog change explicit and leave existing Boxes untouched.

The [#996 review](https://github.com/boxlite-ai/boxlite/pull/996#discussion_r3733706423) asked how users would recognize an outbound allowlist. [`NetworkInfo`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/runtime/types.rs#L366-L380) makes direction explicit with `outbound.allow_net`. BoxLite leaves the inbound allowlist empty and does not enforce it here.

## What could go wrong across versions?

- [#1009](https://github.com/boxlite-ai/boxlite/pull/1009#discussion_r3626984537) preserved the deprecated Rust `auto_remove` option. Omitting `auto_delete` leaves [REST defaults intact](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/rest/types.rs#L313-L319) and lets local runs use the old flag. [Explicit zero](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/runtime/options.rs#L2794-L2817) keeps the Box after stop.
- [#3111](https://github.com/boxlite-ai/boxlite/pull/3111#discussion_r4707164079) kept a single execution route. [Omitting `sync`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/openapi/box.openapi.yaml#L4873-L4880) gives HTTP 201 and an execution ID, while supported synchronous calls return HTTP 200 and a result. [Rust](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/litebox/mod.rs#L171-L179) uses separate methods for the two return types.
- [The compatibility review](https://github.com/boxlite-ai/boxlite/pull/3111#discussion_r4709907704) caught a risk of running a command twice. An older server could start the command asynchronously, then the caller could retry after decoding failed.

The [Rust client](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/rest/litebox.rs#L376-L397) checks support first. Its [test](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/rest/litebox.rs#L4567-L4599) expects `Unsupported` and zero execution requests when support is absent or false.

## What does the user see next?

| Situation | Observable result |
| --- | --- |
| [#3174 · Partial output](https://github.com/boxlite-ai/boxlite/pull/3174#discussion_r4769515096) | With `Sync=true`, Go [`Output`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/go/exec_sync_rest_test.go#L1141-L1179) returns captured stdout and an error matching `ErrOutputTruncated` if stdout was cut short. Unrequested stderr truncation alone leaves it successful. |
| [#1777 · A Python user hits a tunnel error](https://github.com/boxlite-ai/boxlite/pull/1777#discussion_r4214143294) | The [shared error](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/api/src/boxlite-rest/boxlite-proxy.controller.ts#L1055-L1062) names the Box and the inbound-access prerequisite. It avoids implying that users have to switch clients. The [test](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/api/src/boxlite-rest/boxlite-proxy.controller.spec.ts#L454-L470) checks 409 and no tunnel lookup. |
| [#3733 · A user reloads the Box inspector](https://github.com/boxlite-ai/boxlite/pull/3733#issuecomment-7945630368) | The [follow-up](https://github.com/boxlite-ai/boxlite/pull/3775) stores deliberate selections and filters in the [URL](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/dashboard/src/components/BoxTable/useBoxListState.ts#L56-L85). The [browser check](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/dashboard/scripts/quality.mjs#L387-L410) restores `work` and `worker-1` without starting a shell. Back restores the previous Box. |
