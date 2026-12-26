## TL;DR

Give callers the same choices and outcomes in every SDK. Express those choices through each language’s familiar types, names, control flow and error handling.

## Establish the contract before choosing signatures

Inventory public clients at the target revision, including Rust, Python async and sync, Node.js/TypeScript, Go and C. Check convenience wrappers, generated declarations and native bindings where they expose the operation. Trace the call even when the diff touches only one SDK.

| Keep consistent | Adapt to the language |
| --- | --- |
| Meaning, units, precision, allowed ranges, omission and defaults | Naming, option builders, keyword arguments, option objects and setters |
| Result data, identity, ordering and when work is complete | Tuples, structs, objects, multiple returns, promises and callbacks |
| Error category, retry safety, partial results and recovery IDs | Exceptions, rejected promises, typed errors, status codes and output parameters |
| Cancellation effects, resource lifetime and cleanup responsibilities | Contexts, context managers, explicit release and ownership types |

Check established public calls and language guidance before picking a shape. If a binding cannot express a required choice or distinguish two outcomes, report a contract gap.

For example, [Node’s `autoDelete`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/node/lib/native-contracts.ts#L367-L377) and [Go’s `WithAutoDeleteInterval`](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/go/options.go#L548-L555) must distinguish omission from zero. Check the actual REST request. Omission leaves the choice to the server and zero disables automatic deletion.

## Worked example · Create or reuse a named Box

A caller needs to initialize a Box only on creation. Use the same image, a fresh name and compatible options. Keep the first Box alive and repeat the call in the same scope.

| SDK | How the caller learns the outcome |
| --- | --- |
| [Rust](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/src/boxlite/src/runtime/core.rs#L371-L385) | Await `get_or_create` and unpack the successful `(LiteBox, bool)` from the result. |
| [Python async](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/python/src/runtime.rs#L143-L162) and [sync](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/python/boxlite/sync_api/_boxlite.py#L311-L332) | Unpack `box, created` from `get_or_create`. Await only the async call. |
| [Node.js/TypeScript](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/node/lib/native-contracts.ts#L848-L859) | Await `getOrCreate` and read `{ box, created }` from the resolved object. |
| [Go](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/go/runtime.go#L251-L290) | Receive `box, created, err` from `GetOrCreate`. Check `err` first. |
| [C](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/c/include/boxlite.h#L1243-L1254) | Check [submission status](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/c/src/box_handle.rs#L270-L297), then check the [completion callback’s error and handle](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/c/src/runtime.rs#L936-L955) before using `created`. |

```text
Fresh name → success, created=true, ID A → repeat → success, created=false, ID A
Failure    → check the error and resulting state before deciding how to recover
```

The [Go integration test](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/go/get_or_create_integration_test.go#L23-L57) checks both flags and identity. Extend this scenario across SDKs. Verify one Box exists by reading state independently.

In C and Go, failure can also return a false flag. Test that failure cannot be mistaken for reuse.

[Review #855](https://github.com/boxlite-ai/boxlite/pull/855#discussion_r3475428601) explains why ownership matters. After cancellation, a reused Box must survive.

Check what happened to a newly created Box separately. [Go’s cancellation path](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/sdks/go/runtime.go#L244-L250) can leave a new Box persisted.

## Run shared scenarios through each public SDK

1. Define each case once with preconditions, semantic input, expected result or error and independently observable state. Cover omission, explicit defaults, zero, false, invalid input, failure and relevant lifetime boundaries. If omission preserves a switch, start from both states and check that explicit false turns an enabled switch off.
2. Use a thin driver for each language to assert the actual public type, error and completion behavior first. Normalize only representational differences. Never let a driver invent a default, translate success into failure or compensate for missing SDK behavior.
3. Run each case through every SDK on every [applicable runtime](local-cloud.md#prevent-drift-in-tests). Compare languages on the same runtime and runtimes within the same language. Keep the scenarios in CI as shared regression tests.
4. Report a matrix with one row per SDK variant and columns for native and deployed Cloud. Include case IDs, versions and evidence. Mark each cell **pass**, **fail**, **documented unsupported** or **unverified**.

Verify documented refusals where callable. A missing required binding fails parity. Record any intentional scope limit with the reason and affected versions.

A skipped run or a green Rust test cannot establish another SDK’s behavior.

BoxLite’s [domain drivers](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/e2e/lib/domain_client.py#L13-L55) demonstrate this pattern. [Python](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/e2e/sdks/python/e2e_domains.py#L27-L30) checks `()` and [Node](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/e2e/sdks/node/e2e_domains.mjs#L18-L23) checks `undefined` before normalizing success.

The [shared REST scenario](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/e2e/cases/test_subdomain.py#L141-L182) verifies rejection without mutation, repeated unbind and HTTP reachability. Its [stderr checks](https://github.com/boxlite-ai/boxlite/blob/9f16ea5cee0e2f2d0da19bd06f285fae88a0e4c7/apps/e2e/lib/domain_client.py#L105-L114) leave typed error parity unverified.

## Industry precedents

[Azure SDK guidance](https://azure.github.io/azure-sdk/general_introduction.html#design-principles) favors familiar language conventions. [Smithy protocol tests](https://smithy.io/2.0/additional-specs/http-protocol-compliance-tests.html#httprequesttests) check request serialization across languages. [MongoDB’s unified test format](https://specifications.readthedocs.io/en/latest/unified-test-format/unified-test-format/#test-format) also specifies results, errors and final state.

Combine those checks because two clients can send identical requests and expose different outcomes.
