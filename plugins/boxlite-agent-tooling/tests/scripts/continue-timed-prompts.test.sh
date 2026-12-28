#!/usr/bin/env bash
# Exercise Stop continuations without sleeping or contacting GitHub.
set -euo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
git init -q -b feature "$scratch/repo"
git -C "$scratch/repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m fixture
cd "$scratch/repo"
repo="$(pwd -P)"
export CLAUDE_PROJECT_DIR="$repo"
mkdir -p .agents/state
stop() { printf '%s' '{"session_id":"test"}' | bash "$plugin/scripts/continue-timed-prompts.sh"; }
spec="$(jq -nc --arg repo "$repo" --arg head "$(git rev-parse HEAD)" \
  '{binding:{repo:$repo,head:$head,branch:"feature",session:"test"},prefix:"pr-review:",fallback:"keep-draft"}')"
# An expired size request left by an older version neither waits nor orders a split.
jq -nc --argjson spec "$spec" --argjson now "$(date +%s)" '
  {version:2,id:("0" * 32),spec:($spec | .prefix="pr-size-exception:" | .fallback="split"),
   created_at:($now-301),deadline:($now-1),accepted_at:null,status:"pending",response:"",
   fallback_delivered:false}' > "$repo/.agents/state/pr-size-request.json"
out="$(stop)"
[[ -z "$out" ]] || { printf 'FAIL: a leftover size request continued the turn: %s\n' "$out" >&2; exit 1; }
state="$repo/.agents/state/pr-review-request.json"
request="$(bash "$plugin/scripts/timed-user-prompt.sh" request "$state" "$spec")"
out="$(printf '%s' '{"session_id":"test"}' | bash "$plugin/.agents/hooks/stop-gate.sh")"
jq -e '.decision=="block" and (.reason|contains("Have you reviewed"))' <<<"$out" >/dev/null
[[ -z "$(printf '%s' '{"session_id":"other"}' | bash "$plugin/scripts/continue-timed-prompts.sh")" ]]
# A short retry must reach the pending confirmation even when the audit cannot
# retain all claims. A too-large latest message still fails the summary read.
jq -nc '
  def reply($size): {type:"response_item",payload:{type:"message",role:"assistant",
    content:[{type:"output_text",text:("x" * $size)}]}};
  {type:"user",message:{content:"Review."}}, reply(270000),
  {type:"response_item",payload:{type:"message",role:"user",
    content:[{type:"input_text",text:"Verify again."}],
    internal_chat_message_metadata_passthrough:{
      content_item_metadata:[{provenance:{type:"harness",hook:true}}]}}},
  reply(1)' > "$scratch/retry.jsonl"
retry_stop() {
  jq -nc --arg path "$scratch/retry.jsonl" \
    '{session_id:"test",hook_event_name:"Stop",stop_hook_active:true,transcript_path:$path}' |
    BOXLITE_HOOK_HOST=codex bash "$plugin/.agents/hooks/stop-gate.sh"
}
out="$(retry_stop)" || { echo "FAIL: earlier overflow blocked the retry confirmation" >&2; exit 1; }
jq -e '.decision=="block" and (.reason|contains("Have you reviewed"))' <<<"$out" >/dev/null
sed -n '2p' "$scratch/retry.jsonl" > "$scratch/large.jsonl"
mv "$scratch/large.jsonl" "$scratch/retry.jsonl"
rc=0
retry_stop > "$scratch/out" 2> "$scratch/error" || rc=$?
[[ "$rc" == 2 ]] && grep -Fq 'cannot read the final reply' "$scratch/error" ||
  { echo "FAIL: oversized latest reply escaped the summary limit" >&2; exit 1; }

out="$(BOXLITE_HOOK_HOST=generic stop)"
jq -e --argjson request "$request" '
  ($request.id[:12]) as $ref | .decision == "block" and (.reason |
    contains("Have you reviewed") and contains("Keep draft [\($ref)]")
    and contains("Reviewed, proceed [\($ref)]") and contains($request.deadline | tostring))
' <<<"$out" >/dev/null
jq '.created_at -= 301 | .deadline -= 301' "$state" > "$scratch/expired"
mv "$scratch/expired" "$state"
out="$(stop)"
jq -e '.decision=="block" and (.reason|contains("No review acknowledgment was granted"))' <<<"$out" >/dev/null
[[ -z "$(stop)" ]]
id="$(bash "$plugin/scripts/timed-user-prompt.sh" renew "$state" "$(jq -r .id <<<"$request")" \
  'Ask me again.' | jq -r .id)"
jq -nc --arg prompt "Keep draft [${id:0:12}]" \
  '{hook_event_name:"UserPromptSubmit",session_id:"test",prompt:$prompt}' |
  bash "$plugin/.agents/hooks/cancel-verdict-audit.sh" >/dev/null
out="$(stop)"
jq -e '.decision=="block" and (.reason | ascii_downcase | contains("draft") and (contains("split") | not))' \
  <<<"$out" >/dev/null
jq -e '.status == "declined" and .fallback_delivered and .accepted_at == null' "$state" >/dev/null
[[ -z "$(stop)" ]]
# A design decision keeps the agent working until its deadline, then keeps edits blocked.
spec="$(jq '.prefix="design-decision:"|.fallback="keep-blocked"' <<<"$spec")"
state="$repo/.agents/state/design-decision-request.json"
bash "$plugin/scripts/timed-user-prompt.sh" request "$state" "$spec" >/dev/null
out="$(stop)"
jq -e '.decision=="block" and (.reason|contains("pending design-decision") and contains("Deadline:"))' <<<"$out" >/dev/null \
  || { printf 'FAIL: a pending design decision must keep the agent working: %s\n' "$out" >&2; exit 1; }
jq '.created_at -= 301 | .deadline -= 301' "$state" > "$scratch/expired"
mv "$scratch/expired" "$state"
out="$(stop)"
jq -e '.decision=="block" and (.reason|contains("edits stay blocked") and contains("Silence never overrules"))' <<<"$out" >/dev/null \
  || { printf 'FAIL: a design-decision timeout must keep edits blocked: %s\n' "$out" >&2; exit 1; }
# Expiry asks nothing new: the draft stays unposted until a typed choice.
jq -e '.reason | (contains("Do you approve") | not) and contains("original request ID still counts")
  and contains("Keep the draft unposted")
  and contains("Silence never overrules or approves")' <<<"$out" >/dev/null \
  || { printf 'FAIL: an expired design decision must ask nothing new and keep the draft unposted: %s\n' "$out" >&2; exit 1; }
[[ -z "$(stop)" ]]
jq '.version=1 | .deadline=.created_at+180' "$state" > "$scratch/unsupported"
cp "$scratch/unsupported" "$state"
if stop >"$scratch/out" 2>"$scratch/error"; then
  printf 'FAIL: unsupported state did not block continuation\n' >&2
  exit 1
fi
[[ ! -s "$scratch/out" ]]
grep -Fq "unsupported request at $state" "$scratch/error"
cmp "$state" "$scratch/unsupported"
printf 'timed continuations: pending, scope, leftover size, review, and design-decision timeouts passed\n'
