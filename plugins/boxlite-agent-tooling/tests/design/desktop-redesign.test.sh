#!/usr/bin/env bash
# Verify missed choices through the real design gate with isolated Desktop records.
# shellcheck disable=SC2016 # jq variables are expanded by jq, not Bash.
set -euo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=fixtures/decision-gate.sh
source "$plugin/tests/design/fixtures/decision-gate.sh"
# Exercise missed Desktop delivery through the ordinary edit gate. Keep the
# account and recorded messages private to this fixture, even on a live host.
session=01234567-89ab-7012-8000-0123456789ab
export CODEX_THREAD_ID="$session" TEST_ACCOUNT="$scratch/account"
unset CODEX_HOME CLAUDE_CODE_SESSION_ID
REAL_PYTHON="$(python3 -c 'import sys; print(sys.executable)')"
export REAL_PYTHON
mkdir -p "$TEST_ACCOUNT/.codex/sessions/2026/12/01"
rollout="$TEST_ACCOUNT/.codex/sessions/2026/12/01/rollout-2026-12-01T01-02-03-$session.jsonl"
cat > "$scratch/bin/python3" <<'SH'
#!/bin/sh
if [ "${2##*/}" != desktop-redesign.py ]; then exec "$REAL_PYTHON" "$@"; fi
exec "$REAL_PYTHON" -IB -c '
import os, pwd, runpy, sys
from types import SimpleNamespace
pwd.getpwuid = lambda _: SimpleNamespace(pw_dir=os.environ["TEST_ACCOUNT"])
sys.platform = "darwin"
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
' "$2"
SH
chmod +x "$scratch/bin/python3"

desktop_history() {
  jq -nc --arg thread "$session" --arg cwd "$repo" --arg answer "$redesign" \
    --arg mode "$1" --argjson ts "$(jq .created_at "$state")" '
    def event($p): {type:"event_msg",payload:$p};
    def turn($t):
      event({type:"task_started",turn_id:$t,root_turn_id:$t,started_at:$ts,
        turn_attribution:{turn_id:$t,root_turn_id:$t,turn_trigger:"remote_ios",parent_turn_id:null,initiating_agent_path:null}}),
      {type:"turn_context",payload:{cwd:$cwd,turn_id:$t,root_turn_id:$t}};
    def done($t;$item): event({type:"item_completed",thread_id:$thread,turn_id:$t,
      started_at_ms:($ts*1000+1),completed_at_ms:($ts*1000+1),item:$item});
    def message($t;$text;$client):
      {type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:$text}],
        internal_chat_message_metadata_passthrough:{turn_id:$t,create_time:$ts,
          content_item_kinds:["user.text"],content_item_metadata:[{provenance:{type:"user"}}]}}},
      done($t;{type:"UserMessage",id:("m"+$t),content:[{type:"text",text:$text,text_elements:[]}]}+$client);
    {type:"session_meta",payload:{id:$thread,session_id:$thread,cwd:$cwd,originator:"Codex Desktop",
      source:"vscode",thread_source:"user",account_scoped:true}},
    (if $mode!="typed" then
      turn("one"),
      done("one";{type:"AgentMessage",delivery:"async",id:"call_fixture",
        questions:[{title:"Design?",options:[$answer,"Other"]}]}),
      message("one";("<send_user_message_question_reply>\n"+([{question:"Design?",answer:$answer,
        questionItemId:(["request_user_input_async","call_fixture",0]|tojson)}]|tojson)+"\n</send_user_message_question_reply>");{})
    else empty end),
    (if $mode!="card" then turn("two"), message("two";$answer;{client_id:"client"}) else empty end)
  ' > "$rollout"
}
reject_delivery() {
  jq -c "$2" "$scratch/good" > "$rollout"
  gate
  check "$1 blocks edits" test "$gate_status" = 2
  check "$1" json '.status=="expired" and .response==""' "$state"
}
for mode in both card typed; do
  fresh
  redesign="design-decision: $id Redesign Revise the incomplete design"
  printf '%s\n' "$(( $(jq -r .deadline "$state") + 1 ))" > "$DESIGN_REPLY_CLOCK"
  desktop_history "$mode"
  if [[ "$mode" == both ]]; then
    cp "$rollout" "$scratch/good"
    reject_delivery 'wrong question' '(.payload.item | select(.type=="AgentMessage") | .questions[0].title)="Unrelated"'
    reject_delivery 'late question' '(.payload | select(.item.type=="AgentMessage") | .completed_at_ms)+=100000'
    reject_delivery 'different root turn' '(.payload | select(.cwd!=null) | .root_turn_id)="foreign"'
    reject_delivery 'completed turn' '(if .payload.role=="user" then {type:"event_msg",payload:{type:"task_complete"}} else empty end), .'
    reject_delivery 'pasted card' '(.payload.item | select(.id=="mone") | .client_id)="client"'
    reject_delivery 'conflicting answer' 'if .payload.turn_id=="two" or .payload.internal_chat_message_metadata_passthrough.turn_id=="two" then walk(if type=="string" then sub("Redesign";"Overrule") else . end) else . end'
    reject_delivery 'wrong session' '(.payload | select(.type=="item_completed") | .thread_id)="foreign"'
    reject_delivery 'wrong checkout' '(.payload | select(.cwd!=null) | .cwd)="/elsewhere"'
    reject_delivery 'no user provenance' 'del(.payload.internal_chat_message_metadata_passthrough.content_item_metadata[0].provenance)'
    reject_delivery 'time before request' '(.payload | select(.role=="user") | .internal_chat_message_metadata_passthrough.create_time)-=1'
    reject_delivery 'rollback' '., (if .payload.item.id=="mtwo" then {type:"event_msg",payload:{type:"thread_rolled_back"}} else empty end)'
    reject_delivery 'missing completion' 'select(.payload.item.id!="mtwo")'
    reject_delivery 'different decision' 'walk(if type=="string" then sub("Redesign";"Overrule") else . end)'
    rm "$rollout"; ln -s "$scratch/good" "$rollout"
    gate
    check 'symlink still blocks edits' test "$gate_status" = 2
    check 'symlinked history ignored' json '.status=="expired"' "$state"
    rm "$rollout"; cp "$scratch/good" "$rollout"
    export DOC_CHANGED="$scratch/changed.json" DESIGN_REPLY_SWAP="$scratch/provider-count"
    jq --arg body "$design"$'\n\nUnapproved change.' '.body=$body' "$DOC_RESPONSE" > "$DOC_CHANGED"
    printf '0\n' > "$DESIGN_REPLY_SWAP"
    gate
    unset DESIGN_REPLY_SWAP
    check 'revision changed during recovery stays blocked' test "$gate_status" = 2
    check 'changed provider cannot accept the reply' json '.status=="expired"' "$state"
  fi
  gate
  check "Desktop $mode blocks edits" test "$gate_status" = 2
  check "Desktop $mode delivery rejects the old draft" grep -q 'This content already failed its audit' "$scratch/gate-err"
  check "Desktop $mode consumes one exact choice" json --arg a "$redesign" '.status=="consumed" and .response==$a' "$state"
  check "Desktop $mode does not grant approval" json '.verdict=="NONE"' "$audit"
  prior="$(cat "$audit" "$state")"
  gate
  check "Desktop $mode replay preserves state" test "$prior" = "$(cat "$audit" "$state")"
  check "Desktop $mode replay cannot permit edits" test "$gate_status" = 2
done

printf '%d passed, %d failed\n' "$pass" "$fail"
[[ "$fail" == 0 ]]
