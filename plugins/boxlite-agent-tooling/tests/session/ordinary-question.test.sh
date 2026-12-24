#!/usr/bin/env bash
# Ordinary questions: flagged asks get a deadline, Stop holds the turn, silence applies once.
set -euo pipefail
plugin="$(cd "$(dirname "$0")/../.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
unset CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID CLAUDE_PROJECT_DIR BOXLITE_CLAUDE_LOCAL_TIMED_PROMPTS CLAUDE_AFK_TIMEOUT_MS
export PLUGIN_ROOT="$plugin" CLAUDE_PLUGIN_ROOT="$plugin"
export VERDICT_CLASSIFIER_CMD=false VERDICT_AUDITOR_CMD=false
mkdir -p "$scratch/reader/scripts" "$scratch/reader/.agents" "$scratch/repo" "$scratch/bin"
cp "$plugin"/scripts/{question-research.sh,question-research.py,design-worker-broker.py} "$scratch/reader/scripts"
cp -R "$plugin/.agents/lib" "$scratch/reader/.agents/"
# Replace DNS and the transport process; keep the production peer and status checks.
printf '\nsocket.getaddrinfo = lambda *a, **k: [(2, 1, 6, "", ("8.8.8.8", 443))]\n' \
  >> "$scratch/reader/scripts/design-worker-broker.py"
printf '#!/usr/bin/env bash\nprintf "An example project batches updates.\\n"\nprintf "8.8.8.8 200\\n" >&2\n' \
  > "$scratch/bin/curl"
chmod +x "$scratch/bin/curl"
export PATH="$scratch/bin:$PATH"
cd -P "$scratch/repo"
git init -q
echo '.agents/state/' > .gitignore
git add .gitignore
git -c user.email=test@example.invalid -c user.name=test commit -qm base
url=https://example.org/manual
reader="$scratch/reader/scripts/question-research.sh"
host=claude session=ordinary-session
export CLAUDE_CODE_SESSION_ID="$session"
scope="git-$(printf '%s' "$session" | git hash-object --stdin)"
record=".agents/state/ordinary-questions.json.$scope"

fail() { printf 'FAIL %s\n' "$1" >&2; exit 1; }
line() { printf 'Recommendation — Batch writes | Why — Writes are frequent | Trade-off — Reads may lag | Source — [Guide](%s) | Question — %s' "$url" "$1"; }
table='| Option | Pro | Con |
| --- | --- | --- |
| Batch writes (Recommended) | Fewer writes | Slower reads |
| Write immediately | Fast reads | More writes |
| Queue work | Less waiting | More state |'
event() {
  jq -nc --arg id "$session" --arg cwd "$PWD" --arg event "$1" --argjson data "$2" \
    '{session_id:$id,cwd:$cwd,hook_event_name:$event} + $data'
}
prompt() {
  event UserPromptSubmit "$(jq -nc --arg text "$1" '{prompt:$text}')" |
    BOXLITE_HOOK_HOST="$host" bash "$plugin/.agents/hooks/cancel-verdict-audit.sh" >/dev/null
}
stop() {  # text, stop_hook_active -> Stop gate output
  event Stop "$(jq -nc --arg text "$1" --argjson retry "${2:-false}" \
    '{last_assistant_message:$text,stop_hook_active:$retry}')" |
    BOXLITE_HOOK_HOST="$host" bash "$plugin/.agents/hooks/stop-gate.sh"
}
ask() { stop "$table"$'\n\n'"$(line "$1")" "${2:-false}"; }
state() { jq -r --arg q "$1" '[.entries[] | select(.question == $q) | .status] | last // "none"' "$record"; }
count() { jq --arg q "$1" '[.entries[] | select(.question == $q)] | length' "$record"; }
expire() { jq '.entries |= map(if .status == "pending" then .deadline = 0 else . end)' "$record" > "$scratch/r"; mv "$scratch/r" "$record"; }
blocks_with() { jq -e --arg text "$2" '.decision == "block" and (.reason | contains($text))' <<<"$1" >/dev/null || fail "$3"; }

one='How should writes be grouped?'
two='Where should reads go?'
prompt 'Plan the change'
"$reader" --ordinary "$one" "$url" "$two" "$url" >/dev/null
ask "$two" >/dev/null
[[ ! -e "$record" ]] || fail 'an unflagged question must not get a deadline'
out="$(ask "$one")"
[[ "$(state "$one")" == pending ]] || fail 'a flagged question gets a pending deadline'
blocks_with "$out" 'waiting for a reply until Unix' 'Stop holds the turn while the deadline runs'
out="$(stop 'Still working.' true)"
blocks_with "$out" 'waiting for a reply' 'continuation Stops keep waiting'
ask "$one" true >/dev/null
[[ "$(count "$one")" == 1 ]] || fail 'the same pending question must not restart'
echo 'PASS a flagged question waits, an unflagged one does not, and a repeat keeps its clock'

expire
out="$(stop 'Still working.' true)"
blocks_with "$out" 'No reply in 5 minutes' 'the deadline applies the recommendation'
blocks_with "$out" "$one → Batch writes" 'the apply instruction names the question and recommendation'
[[ "$(state "$one")" == applied ]] || fail 'the entry becomes applied'
ask "$one" true >/dev/null
[[ "$(count "$one")" == 1 && "$(state "$one")" == applied ]] || fail 'an apply reply repeating the question must not restart it'
out="$(stop 'Applied Batch writes.' true)"
[[ "$out" != *'No reply in 5 minutes'* && "$out" != *'waiting for a reply'* ]] || fail 'apply is delivered once'
echo 'PASS silence applies the recommendation once and a repeat does not restart it'

for frame in '<task-notification><task-id>b1</task-id></task-notification>' \
    '<agent-message from="worker">report</agent-message>' \
    '<cross-session-message from="peer">hi</cross-session-message>' \
    $'boxlite-scheduled: pr-watch\nRun the keepalive'; do
  prompt "$frame"
  [[ "$(state "$one")" == applied ]] || fail "an internal prompt must not count as a reply: ${frame:0:24}"
done
prompt $'<task-notification><task-id>b2</task-id></task-notification>\nActually, use queues.\n<task-notification><task-id>b3</task-id></task-notification>'
[[ "$(state "$one")" == answered ]] || fail 'human text after a frame is a reply'
"$reader" --ordinary "$one" "$url" >/dev/null
ask "$one" >/dev/null
[[ "$(state "$one")" == pending ]] || fail 'a re-ask after a human reply gets a fresh deadline'
echo 'PASS host frames and the heartbeat are not replies; a re-ask after one gets a fresh deadline'

# A reply above the helper's 1 MiB input cap must still end the deadline.
head -c 1100000 /dev/zero | tr '\0' 'x' |
  jq -Rsc --arg id "$session" --arg cwd "$PWD" '{session_id:$id,cwd:$cwd,hook_event_name:"UserPromptSubmit",prompt:.}' |
  BOXLITE_HOOK_HOST="$host" bash "$plugin/.agents/hooks/cancel-verdict-audit.sh" >/dev/null
"$reader" --ordinary "$two" "$url" >/dev/null
ask "$two" >/dev/null
jq --arg q "$two" '.entries |= map(if .question == $q then .deadline = 1 else . end)' "$record" > "$scratch/r"; mv "$scratch/r" "$record"
"$reader" --ordinary "$two" "$url" >/dev/null
stop "${table//Batch writes/Queue writes}"$'\n\n'"$(line "$two" | sed 's/Batch writes/Queue writes/')" true >/dev/null
jq -e --arg q "$two" '[.entries[] | select(.question == $q)] | length == 1 and .[0].recommendation == "Queue writes"
  and .[0].deadline > 1' "$record" >/dev/null || fail 'a changed recommendation replaces the entry and restarts its clock'
[[ "$(state "$one")" == answered && "$(state "$two")" == pending ]] || fail 'a human prompt answers pending entries'
git -c user.email=test@example.invalid -c user.name=test commit -q --allow-empty -m next
git switch -q -c other
expire
out="$(stop 'Still working.' true)"
blocks_with "$out" "$two → Queue writes" 'a commit and branch switch keep the entry'
echo 'PASS a commit and branch switch keep the deadline'

# Stop may run from another project folder; the record follows the payload cwd.
mkdir "$scratch/other"
git -C "$scratch/other" init -q
"$reader" --ordinary "$two" "$url" >/dev/null 2>&1 || true
jq --arg q "$two" '.entries |= map(if .question == $q then .status = "pending" | .deadline = 0 else . end)' "$record" > "$scratch/r"; mv "$scratch/r" "$record"
out="$(event Stop '{"last_assistant_message":"Still working.","stop_hook_active":true}' |
  (cd "$scratch/other" && CLAUDE_PROJECT_DIR="$scratch/other" BOXLITE_HOOK_HOST="$host" bash "$plugin/.agents/hooks/stop-gate.sh"))"
blocks_with "$out" "$two → Queue writes" 'Stop from another folder still finds the record'
echo 'PASS the record follows the payload cwd'

prompt '<send_user_message_question_reply>[{"answer":"Batch writes"}]</send_user_message_question_reply>'
[[ "$(state "$two")" == answered ]] || fail 'a Codex question reply counts as a human reply'
echo 'PASS a Codex question reply ends the deadline'

# Native routes: only launcher cards with flagged questions; the Codex sync tool never.
card() {  # tool, question line -> PreToolUse decision through the question hook
  local options='[{"label":"Batch writes (Recommended)","description":"Pro — Fewer writes | Con — Slower reads"},
    {"label":"Write immediately","description":"Pro — Fast reads | Con — More writes"},
    {"label":"Queue work","description":"Pro — Less waiting | Con — More state"}]'
  event PreToolUse "$(jq -nc --arg tool "$1" --arg q "$2" --argjson options "$options" \
    '{tool_name:$tool,tool_use_id:"call_card",tool_input:{questions:[{question:$q,header:"Writes",multiSelect:false,options:$options}]}}')" |
    BOXLITE_HOOK_HOST="$host" bash "$plugin/.agents/hooks/question-research.sh"
}
routed() { if "$@" >/dev/null 2>"$scratch/err" || ! grep -q 'Ask in plain text' "$scratch/err"; then fail "expected route denial: $*"; fi; }
three='Which cache should hold drafts?'
prompt 'Plan cards'
"$reader" "$three" "$url" >/dev/null
routed card AskUserQuestion "$(line "$three")"
export BOXLITE_CLAUDE_LOCAL_TIMED_PROMPTS=1 CLAUDE_AFK_TIMEOUT_MS=300000
routed card AskUserQuestion "$(line "$three")"
"$reader" --ordinary "$three" "$url" >/dev/null
card AskUserQuestion "$(line "$three")" >/dev/null || fail 'a flagged launcher card is allowed'
[[ "$(state "$three")" == pending ]] || fail 'a launcher card records its deadline'
(
  host=codex; unset CLAUDE_CODE_SESSION_ID; export CODEX_THREAD_ID="$session"
  prompt 'Plan the Codex ask'
  "$reader" --ordinary "$three" "$url" >/dev/null
  routed card request_user_input "$(line "$three")"
)
fixed_ask='Should this PR stay whole or be split?'
prompt 'Plan the size'
"$reader" --ordinary "$fixed_ask" "$url" >/dev/null
routed card AskUserQuestion "$(line "$fixed_ask")"
[[ "$(state "$fixed_ask")" == none ]] || fail 'a flagged fixed ask never gets a deadline'
echo 'PASS only flagged launcher cards may block; other cards, fixed asks and the sync tool are denied'

post() {  # tool_response JSON -> PostToolUse output through the shared card hook
  event PostToolUse "$(jq -nc --arg q "$(line "$three")" --argjson response "$1" \
    '{tool_name:"AskUserQuestion",tool_use_id:"call_card",tool_input:{questions:[{question:$q}]},tool_response:$response}')" |
    BOXLITE_HOOK_HOST=claude bash "$plugin/.agents/hooks/pr-review-question.sh"
}
post "$(jq -nc --arg q "$(line "$three")" '{answers:{($q):"Queue work"}}')" >/dev/null
[[ "$(state "$three")" == answered ]] || fail 'an answered card ends the entry'
reask_card() { prompt "$1"; "$reader" --ordinary "$three" "$url" >/dev/null; card AskUserQuestion "$(line "$three")" >/dev/null; }
reask_card 'Ask again'
post '{}' >/dev/null
[[ "$(state "$three")" == answered ]] || fail 'a dismissed card ends the entry without applying'
reask_card 'Ask once more'
out="$(post '{"afkTimeoutMs":300000}')"
[[ "$(state "$three")" == applied ]] || fail 'an unanswered timeout applies the entry'
jq -e '.hookSpecificOutput.additionalContext | contains("No reply in 5 minutes")' <<<"$out" >/dev/null ||
  fail 'the card timeout returns the apply instruction'
echo 'PASS card answers and dismissals end the deadline; only a timeout applies it'

grep -q 'Never infer consent for fixed approvals' "$plugin/.agents/skills/boxlite-research/SKILL.md" ||
  fail 'boxlite-research scopes the consent rule to fixed approvals'
if grep -q 'Never infer consent' "$plugin/.agents/prompts/questions/research-required.md"; then
  fail 'the research prompt no longer forbids an applied default'
fi
grep -q 'unless an unanswered ordinary question applied it' "$plugin/guidance/workflow.md" ||
  fail 'the workflow pause rule names the ordinary-question exception'
echo 'PASS consent and pause rules are scoped to fixed approvals'

printf '{"version":1,"entries":[{"question":"q"}]}\n' > "$record"
if stop 'Still working.' true >/dev/null 2>&1; then fail 'an invalid record must fail closed'; fi
echo 'PASS an invalid record fails closed'
