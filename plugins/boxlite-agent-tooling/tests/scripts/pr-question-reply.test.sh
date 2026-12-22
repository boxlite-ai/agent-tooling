#!/usr/bin/env bash
# Exercise the actual UserPromptSubmit receiver against timed PR requests.
set -euo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/bin" "$scratch/repo/.agents/state"
export PR_REPLY_CLOCK="$scratch/clock"
cat > "$scratch/bin/date" <<'CLOCK'
#!/usr/bin/env bash
cat "$PR_REPLY_CLOCK"
CLOCK
chmod +x "$scratch/bin/date"
export PATH="$scratch/bin:$PATH"
cd -P "$scratch/repo"
git init -q -b fixture
git -c user.name=Fixture -c user.email=fixture@example.invalid commit --allow-empty -qm initial
head="$(git rev-parse HEAD)"
state="$PWD/.agents/state"
cli="$plugin/scripts/timed-user-prompt.sh"
hook="$plugin/.agents/hooks/cancel-verdict-audit.sh"
submit() {
  jq -nc --arg prompt "$1" --arg session "${2:-operator}" --arg cwd "$PWD" \
    '{hook_event_name:"UserPromptSubmit",session_id:$session,prompt:$prompt,cwd:$cwd}' \
    | BOXLITE_HOOK_HOST="${host:-codex}" CLAUDE_PROJECT_DIR="$PWD" bash "$hook" > "$scratch/reply"
}
request() {
  jq -nc --arg prefix "$2" --arg fallback "$3" --arg repo "$PWD" --arg head "${4:-$head}" '
    {prefix:$prefix,fallback:$fallback,
     binding:{repo:$repo,root:$repo,branch:"fixture",head:$head,session:"operator"}}' \
    | bash "$cli" request "$1" "$(cat)" | jq -er .id
}
pending() { jq -e '.status=="pending" and .response==""' "$1" >/dev/null; }
size="$state/pr-size-request.json"
review="$state/pr-review-request.json"
marker="$state/pr-reviewed.json"
for host in codex claude; do
  rm -f "$size" "$review"
  printf '1000\n' > "$PR_REPLY_CLOCK"
  size_id="$(request "$size" 'pr-size-exception:' split)"
  review_id="$(request "$review" 'pr-review:' keep-draft)"
  size_reply="pr-size-exception: $size_id Bypass limit"
  review_reply="Reviewed, proceed [${review_id:0:12}]"
  submit "reviewed: $review_id Keep draft"
  if ! pending "$review"; then
    printf 'FAIL: old free text granted approval for Keep draft\n' >&2
    exit 1
  fi
  submit 'Bypass limit'
  submit "$size_reply" wrong-session
  submit "$review_reply" wrong-session
  submit "Reviewed, proceed"
  submit "$review_reply"$'\nextra'
  submit "pr-review: $review_id Reviewed, proceed"
  submit 'reviewed: response to a superseded request'
  if ! pending "$review"; then
    printf 'FAIL: an unbound review reply authorized the current request\n' >&2
    exit 1
  fi
  submit 'pr-size-exception: 00000000000000000000000000000000 Bypass limit'
  submit 'reviewed: 00000000000000000000000000000000 verified another request'
  submit "$(printf '%s\nextra' "$size_reply")"
  pending "$size"
  pending "$review"

  printf '1299\n' > "$PR_REPLY_CLOCK"
  submit "$size_reply"
  jq -e --arg reply "$size_reply" '.status=="accepted" and .response==$reply and .deadline==1300' "$size" >/dev/null
  submit "$review_reply"
  jq -e --arg reply "Reviewed, proceed" '.status=="accepted" and .response==$reply and .accepted_at==1299' "$review" >/dev/null
  [[ ! -e "$marker" ]]
  printf '1300\n' > "$PR_REPLY_CLOCK"
  submit "$review_reply"
  jq -e '.accepted_at==1299' "$review" >/dev/null
done

# Extract the exact card requested by the production renderer. Dispatch alone grants nothing.
# shellcheck source=../../.agents/lib/user-question.sh
source "$plugin/.agents/lib/user-question.sh"
render_card() {
  BOXLITE_HOOK_HOST="$1" user_question instruction "$plugin" "$(cat "$review")" |
    sed -n 's/^[^{]*\({"questions":.*}\)$/\1/p' | jq -ce 'select(.questions | length == 1)'
}
envelope() {
  printf '<send_user_message_question_reply>\n%s\n</send_user_message_question_reply>\n' "$1"
}
rm -f "$review"
printf '1350\n' >"$PR_REPLY_CLOCK"
review_id="$(request "$review" 'pr-review:' keep-draft)"
card="$(render_card codex)"
reply="$(jq -c '.questions[0] | [{question:.title,answer:.options[1],
  questionItemId:"[\"request_user_input_async\",\"call_fixture\",0]"}]' <<<"$card")"
host=claude
submit "$(envelope "$reply")"
pending "$review"
host=codex
for mutation in '.[0].answer="yes"' '.[0].question+=" extra"' '. + .' '.[0].questionItemId="[]"' \
  '.[0].answer+="\nextra"' '.[0].answer="Show diff"' '.[0].extra=true'; do
  submit "$(envelope "$(jq -c "$mutation" <<<"$reply")")"
  pending "$review"
done
submit "$(envelope "$reply")" wrong-session
submit '{"accepted":true}'
pending "$review"
submit "$(envelope "$reply")"
jq -e '.status=="accepted" and .response=="Reviewed, proceed"' "$review" >/dev/null
bash "$cli" consume "$review" "$review_id" >/dev/null
review_id="$(request "$review" 'pr-review:' keep-draft)"
submit "$(envelope "$reply")"
pending "$review"
card="$(render_card codex)"
submit "$(envelope "$(jq -c --argjson card "$card" '.[0].question=$card.questions[0].title |
  .[0].answer=$card.questions[0].options[0]' <<<"$reply")")"
jq -e '.status=="declined" and .accepted_at==null' "$review" >/dev/null
grep -Fq "Review declined" "$scratch/reply"

# Claude must present this exact unanswered question before the matching tool can answer.
native() {
  BOXLITE_HOOK_HOST=claude CLAUDE_PROJECT_DIR="$PWD" \
    bash "$plugin/.agents/hooks/pr-review-question.sh" <<<"$1" >"$scratch/native" 2>&1
}
reject_native() {
  if native "$1"; then printf 'FAIL: native event accepted\n' >&2; exit 1; fi
  pending "$review"
}
rm -f "$review"
review_id="$(request "$review" 'pr-review:' keep-draft)"
unset BOXLITE_CLAUDE_LOCAL_TIMED_PROMPTS
fallback="$(BOXLITE_HOOK_HOST=claude user_question instruction "$plugin" "$(cat "$review")")"
[[ "$fallback" == *"Reviewed, proceed [${review_id:0:12}]"* && "$fallback" != *AskUserQuestion* ]]
export BOXLITE_CLAUDE_LOCAL_TIMED_PROMPTS=1 CLAUDE_AFK_TIMEOUT_MS=300000
card="$(render_card claude)"
pre="$(jq -c '{hook_event_name:"PreToolUse",session_id:"operator",tool_name:"AskUserQuestion",
  tool_use_id:"tool_123",tool_input:.}' <<<"$card")"
post="$(jq -c '.hook_event_name="PostToolUse" | .tool_input.questions[0] as $q |
  .tool_response={answers:{($q.question):$q.options[1].label}}' <<<"$pre")"
native "$(jq '.tool_input.questions[0].question="Unrelated?" | .tool_input.questions[0].header="Other"' <<<"$pre")"
reject_native "$post"
reject_native "$(jq '.tool_input.answers={}' <<<"$pre")"
reject_native "$(jq '.tool_input.questions[0].options |= reverse' <<<"$pre")"
BOXLITE_CLAUDE_LOCAL_TIMED_PROMPTS=0 reject_native "$pre"
native "$pre"
pending "$review"
reject_native "$pre"
submit "Reviewed, proceed [${review_id:0:12}]"
pending "$review"
for mutation in '.tool_use_id="wrong"' '.session_id="foreign"' '.tool_response.afkTimeoutMs=300000' \
  '.tool_response.followUp=true' '.tool_response.answers={}' '.tool_response.response="Other"' \
  '.tool_response.answers[]="yes"' '.tool_response.answers.extra="Reviewed, proceed"' \
  '.tool_response.annotations[.tool_input.questions[0].question].unanswered=true'; do
  reject_native "$(jq "$mutation" <<<"$post")"
done
native "$post"
jq -e '.status=="accepted" and .response=="Reviewed, proceed" and (has("review_tool")|not)' "$review" >/dev/null
if native "$post"; then printf 'FAIL: replayed Claude approval\n' >&2; exit 1; fi
unset BOXLITE_CLAUDE_LOCAL_TIMED_PROMPTS CLAUDE_AFK_TIMEOUT_MS

# A changed HEAD and a reply at the deadline grant nothing.
rm -f "$size" "$review"
printf '1500\n' > "$PR_REPLY_CLOCK"
size_id="$(request "$size" 'pr-size-exception:' split)"
review_id="$(request "$review" 'pr-review:' keep-draft 0000000000000000000000000000000000000000)"
submit "Reviewed, proceed [${review_id:0:12}]"
pending "$review"
rm -f "$review"
review_id="$(request "$review" 'pr-review:' keep-draft)"
printf '1800\n' > "$PR_REPLY_CLOCK"
submit "pr-size-exception: $size_id Bypass limit"
submit "Reviewed, proceed [${review_id:0:12}]"
jq -se 'all(.[]; .response=="")' "$size" "$review" >/dev/null

rm -f "$size"
printf '1900\n' > "$PR_REPLY_CLOCK"
size_id="$(request "$size" 'pr-size-exception:' split)"
submit "pr-size-exception: $size_id Split PR"
jq -e '.status=="declined"' "$size" >/dev/null

# Replacing an unsupported record never starts another request or relays its response.
jq '.version=1 | del(.accepted_at) | .question_tool_id=""' "$review" > "$scratch/legacy"
cp "$scratch/legacy" "$review"
submit "Reviewed, proceed [${review_id:0:12}]"
grep -Fq "unsupported request at $review" "$scratch/reply"
cmp "$scratch/legacy" "$review"
printf 'PR replies: host routing, binding, deadlines, split, and unsupported state passed\n'
