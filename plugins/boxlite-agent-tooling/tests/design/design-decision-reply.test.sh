#!/usr/bin/env bash
# Exercise question generation, real UserPromptSubmit dispatch, and edit re-entry.
# shellcheck disable=SC2016 # jq variables are expanded by jq, not Bash.
set -euo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=fixtures/decision-gate.sh
source "$plugin/tests/design/fixtures/decision-gate.sh"
envelope() {
  printf '<send_user_message_question_reply>\n%s\n</send_user_message_question_reply>\n' \
    "$(jq -nc --arg question "$1" --arg answer "$2" \
      '[{questionItemId:"[\"request_user_input_async\",\"call_fixture\",0]",question:$question,answer:$answer}]')"
}
prompt() {
  jq -nc --arg prompt "$1" --arg session "${2:-$session}" --arg cwd "$repo" \
    '{hook_event_name:"UserPromptSubmit",session_id:$session,cwd:$cwd,prompt:$prompt}' \
    | (cd "$repo" && bash "$plugin/.agents/hooks/cancel-verdict-audit.sh") > "$scratch/reply"
}
unchanged() {
  local before
  before="$(cat "$state")"
  prompt "$2" "${3:-$session}"
  check "$1" test "$(cat "$state")" = "$before"
}
for timing in pending expired; do
  fresh
  if [[ "$timing" == expired ]]; then
    printf '%s\n' "$(( $(jq -r .deadline "$state") + 1 ))" > "$DESIGN_REPLY_CLOCK"
    bash "$timed" status "$state" "$id" >/dev/null
    bash "$timed" fallback "$state" "$id" >/dev/null
  fi
  prompt "$answer"
  check "$timing typed reply records the exact human directive" json --arg answer "$answer" \
    '.status=="accepted" and .response==$answer and (.fallback_delivered|not)' "$state"
  gate
  check "$timing Reflect again still denies edits" test "$gate_status" = 2
  check "$timing Reflect again reaches reflection" grep -q 'scripts/design-doc.sh" reflect' "$scratch/gate-err"
  check "$timing Reflect again grants one extra audit without PASS" json '.extra and .verdict=="FAIL"' "$audit"
  check "$timing decision is consumed once" json '.status=="consumed"' "$state"
done
if [[ "${1:-}" == --reproducer ]]; then
  printf '%d passed, %d failed\n' "$pass" "$fail"; [[ "$fail" == 0 ]]; exit
fi

fresh
for choice in Redesign 'Reflect again' Overrule; do
  check "text includes the bound $choice reply" grep -Fq "design-decision: $id $choice <reason>" "$scratch/gate-err"
done
check 'generated design question uses text' grep -Fq 'Ask once in plain text' "$scratch/gate-err"
valid="$answer"
unchanged 'wrong session cannot answer' "$valid" other-session
unchanged 'old asynchronous envelope cannot answer' "$(envelope 'Old question' "$valid")"
unchanged 'unbound typed choice cannot answer' 'design-decision: Overrule Accept this exact design'
unchanged 'another request ID cannot answer' "design-decision: 00000000000000000000000000000000 Overrule wrong request"
unchanged 'tool acceptance is not a human decision' '{"accepted":true}'
git -C "$repo" checkout -qb another
unchanged 'another branch cannot answer' "$valid"
git -C "$repo" checkout -q feature
old_head="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" -c core.hooksPath=/dev/null -c user.name=test -c user.email=test@example.invalid \
  commit -qm newer --allow-empty
unchanged 'another HEAD cannot answer' "$valid"
git -C "$repo" checkout -q --detach "$old_head"
unchanged 'detached HEAD cannot answer a branch request' "$valid"
git -C "$repo" checkout -q feature

foreign_state="$state"
fresh
cp "$state" "$scratch/own-request"
cp "$foreign_state" "$state"
unchanged 'request belonging to another repository is rejected' "$valid"
cp "$scratch/own-request" "$state"

check 'Redesign states that it posts' grep -Eq 'Redesign <reason>. — .*post it to this design' "$scratch/gate-err"
check 'Reflect again states that it posts' grep -Eq 'Reflect again <reason>. — .*post the revision to this design' "$scratch/gate-err"

old_id="$id"; old_reply="$answer"
publish "$design"$'\n\nChanged scope.'
gate
check 'changed design content creates a new request' test "$(jq -r .id "$state")" != "$old_id"
unchanged 'old typed reply cannot answer replacement request' "$old_reply"

fresh
old_reply="$answer"
prompt "$old_reply"
gate
unchanged 'consumed reply cannot be recorded twice' "$old_reply"

for choice in Redesign Overrule; do
  fresh
  prompt "design-decision: $id $choice Use the selected recovery"
  gate
  if [[ "$choice" == Redesign ]]; then
    check 'Redesign requires fresh content' grep -q 'This content already failed its audit' "$scratch/gate-err"
    check 'Redesign names its only destination' grep -Fq "$(jq -r .url "$audit")" "$scratch/gate-err"
    check 'Redesign asks for no second approval' test "$(grep -Eic 'do you approve|ask once' "$scratch/gate-err")" = 0
  else
    check 'Overrule permits the edit' test "$gate_status" = 0
    check 'Overrule is OVERRIDDEN, never PASS' json '.verdict=="OVERRIDDEN"' "$audit"
  fi
  check "$choice consumes its request" json '.status=="consumed"' "$state"
done

# Another design with the same text stays blocked and names its own URL.
fresh
prompt "design-decision: $id Redesign Use the selected recovery"
gate
original_url="$url"; url="${url%/*}/987654"
publish "$design"
(cd "$repo" && bash "$cli" register "$url") >/dev/null
gate
check 'a rebound design stays blocked' test "$gate_status" = 2
check 'a rebound design names its own URL' grep -qF "Post it to $url." "$scratch/gate-err"
url="$original_url"

# The second provider read inside decide must not authorize different content.
fresh
prompt "design-decision: $id Overrule Accept this exact design"
export DOC_CHANGED="$scratch/changed.json" DESIGN_REPLY_SWAP="$scratch/provider-count"
jq --arg body "$design"$'\n\nUnapproved change.' '.body=$body' "$DOC_RESPONSE" > "$DOC_CHANGED"
printf '0\n' > "$DESIGN_REPLY_SWAP"
gate
unset DESIGN_REPLY_SWAP
check 'second-read substitution denies the edit' test "$gate_status" = 2
check 'second-read substitution cannot receive prior Overrule' json '.verdict=="FAIL"' "$audit"
check 'rejected substitution does not consume the reply' json '.status=="accepted"' "$state"

# Both history snapshots come from production transitions in the same checkout.
fresh
cp "$audit" "$scratch/prior-audit"
cp "$state" "$scratch/prior-request"
prompt "design-decision: $id Overrule Close the first cycle"
gate
rm -f "$audit" "${audit%/*}/agent-tooling-design-advice.json"
record_fail; record_fail
cp "$audit" "$scratch/later-audit"
cp "$scratch/prior-audit" "$audit"
cp "$scratch/prior-request" "$state"
prompt "design-decision: $id Overrule Accept the first cycle only"
export DESIGN_REPLY_HISTORY="$scratch/later-audit" DESIGN_REPLY_AUDIT="$audit"
export DESIGN_REPLY_SWAP="$scratch/provider-count"
cp "$DOC_RESPONSE" "$DOC_CHANGED"
printf '0\n' > "$DESIGN_REPLY_SWAP"
gate
unset DESIGN_REPLY_SWAP DESIGN_REPLY_HISTORY DESIGN_REPLY_AUDIT
check 'changed audit history denies the decision' test "$gate_status" = 2
check 'changed audit history retains its FAIL' json '.verdict=="FAIL"' "$audit"
check 'history rejection does not consume the reply' json '.status=="accepted"' "$state"

printf '%d passed, %d failed\n' "$pass" "$fail"
[[ "$fail" == 0 ]]
