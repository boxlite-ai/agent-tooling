---
name: subagent-intro
used-by: .agents/lib/subagent.sh
placeholders: agent
---
Spawn the {{agent}} subagent SYNCHRONOUSLY; its result must exist before you
continue. Use the route below that your harness provides.

The audit task is one JSON string, shared by every route shown. Decode it
exactly once; do not duplicate, paraphrase, or rebuild it.
