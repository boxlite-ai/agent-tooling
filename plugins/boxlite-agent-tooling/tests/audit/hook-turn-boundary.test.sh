#!/usr/bin/env bash
# A later retry must find the nearest genuine request, even when it quotes a hook.
set -euo pipefail
plugin_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
# shellcheck source=../lib/assert.sh
source "$plugin_root/tests/lib/assert.sh"
# shellcheck source=../../.agents/lib/verdict-audit-state.sh
source "$plugin_root/.agents/lib/verdict-audit-state.sh"

feedback="$(jq -nc '{
  type:"response_item", payload:{type:"message",role:"user",
    content:[{type:"input_text",text:"<hook_prompt>Check proof</hook_prompt>"}],
    internal_chat_message_metadata_passthrough:{
      content_item_metadata:[{provenance:{type:"harness",hook:true}}]}}}')"
cat > "$fixture/prefix" <<'JSONL'
{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Verify."}]}}
{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Original."}]}}
JSONL
new_request="$(wc -c < "$fixture/prefix" | tr -d ' ')"

check_boundary() {
  local name="$1" change="$2" expected="${3:-$new_request}" actual
  # Follow each candidate with one more confirmed retry, so selecting the
  # last user-role record is wrong for both real and injected candidates.
  {
    cat "$fixture/prefix"
    jq -cr "$change" <<<"$feedback"
    printf '%s\n' '{"role":"assistant","content":"Revision."}' "$feedback" \
      '{"role":"assistant","content":"Final."}'
  } > "$fixture/source"
  local snapshot="$fixture/snapshot-$pass-$fail"
  verdict_audit_snapshot_final_turn "$fixture/source" "$snapshot" 67108864 262144
  actual="$(jq -er '.native_range.start_byte' "$snapshot")"
  check_eq "$name" "$actual" "$expected"
}

meta='.payload.internal_chat_message_metadata_passthrough.content_item_metadata'
check_boundary 'multiple attributed blocks' ".payload.content += .payload.content | $meta += $meta" 0
check_boundary 'hook without recognizable markup' '.payload.content[0].text = "Check again."' 0
check_boundary 'user quoting the same hook' "${meta}[0].provenance = {type:\"user\"}"
check_boundary 'hook flag on user provenance' "${meta}[0].provenance.type = \"user\""
check_boundary 'new request' ".payload.content[0].text = \"Next task.\" | del($meta)"
check_boundary 'no attribution' 'del(.payload.internal_chat_message_metadata_passthrough)'
check_boundary 'mixed user and hook' ".payload.content += .payload.content | $meta += [{provenance:{type:\"user\"}}]"
check_boundary 'non-text alongside text' ".payload.content += [{type:\"input_image\"}] | $meta += $meta"
check_boundary 'missing metadata entry' '.payload.content += .payload.content'
check_boundary 'extra metadata entry' "$meta += $meta"
check_boundary 'malformed metadata' "$meta = {}"
check_boundary 'missing provenance' "del(${meta}[0].provenance)"
check_boundary 'malformed provenance' "${meta}[0].provenance = []"
check_boundary 'unrelated envelope' '.type = "event_msg"'
check_boundary 'metadata on generic user' '.payload'
check_boundary 'empty input text' '.payload.content[0].text = ""'
check_boundary 'numeric input text' '.payload.content[0].text = 1'
# Insert the literal after serialization so jq cannot round the number.
check_boundary 'large numeric input text' '
  .payload.content[0].text = "number" | tojson | sub("\"number\""; "1234567890123456789012345")'
check_boundary 'the same digits as text' '.payload.content[0].text = "1234567890123456789012345"' 0
for flag in false 1 '"true"' null; do
  check_boundary "invalid hook flag $flag" "${meta}[0].provenance.hook = $flag"
done

# A transcript-only summary must never return the previous attempt while Stop
# is waiting for this one. Commentary is still evidence for the full audit.
# shellcheck source=../../.agents/lib/reply-summary.sh
source "$plugin_root/.agents/lib/reply-summary.sh"
cat "$fixture/prefix" > "$fixture/retry.jsonl"
printf '%s\n' "$feedback" >> "$fixture/retry.jsonl"
summary="$(reply_summary_last_text "$fixture/retry.jsonl" "$fixture")"
check_eq "feedback alone cannot release the previous reply" "$summary" ""
jq -nc '{type:"response_item",payload:{type:"message",role:"assistant",phase:"commentary",
  content:[{type:"output_text",text:"Still working."}]}}' >> "$fixture/retry.jsonl"
summary="$(reply_summary_last_text "$fixture/retry.jsonl" "$fixture")"
check_eq "commentary does not supply a missing final reply" "$summary" ""
assert_result
