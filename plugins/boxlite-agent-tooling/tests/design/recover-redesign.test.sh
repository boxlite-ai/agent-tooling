#!/usr/bin/env bash
# A submit-time interruption can leave a complete delivery in a second checkout.
# shellcheck disable=SC2016 # jq expressions
set -euo pipefail
plugin="$(cd "$(dirname "$0")/../.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
# shellcheck source=../lib/assert.sh
source "$plugin/tests/lib/assert.sh"
# shellcheck source=fixtures/worker-fixture.sh
source "$plugin/tests/design/fixtures/worker-fixture.sh"
unset GIT_DIR GIT_WORK_TREE GH_HOST GH_REPO CLAUDE_PROJECT_DIR CLAUDE_CODE_SESSION_ID
export PLUGIN_ROOT="$plugin" BOXLITE_HOOK_HOST=codex
export CODEX_THREAD_ID=01234567-89ab-7654-8000-0123456789ab
export DOC_RESPONSE="$scratch/doc.json" TEST_ACCOUNT="$scratch/account"
RECEIPT_TIME="$(date +%s)"
mkdir -p "$scratch/bin" "$TEST_ACCOUNT/.codex/sessions/2026/12/01"
cat > "$scratch/bin/gh" <<'SH'
#!/bin/sh
cat "$DOC_RESPONSE"
SH
cat > "$scratch/bin/date" <<'SH'
#!/bin/sh
echo "$TEST_CLOCK"
SH
export TEST_CLOCK=$((RECEIPT_TIME - 600))
chmod +x "$scratch/bin/"*
export REAL_PYTHON
REAL_PYTHON="$(command -v python3)"
cat > "$scratch/bin/python3" <<'SH'
#!/bin/sh
if [ "${2##*/}" != design-delivery.py ]; then exec "$REAL_PYTHON" "$@"; fi
exec "$REAL_PYTHON" -IB -c '
import os, pwd, runpy, sys
from types import SimpleNamespace
pwd.getpwuid = lambda _: SimpleNamespace(pw_dir=os.environ["TEST_ACCOUNT"])
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
' "$2"
SH
chmod +x "$scratch/bin/python3"
unset CODEX_HOME
export PATH="$scratch/bin:$PATH"

primary="$scratch/main"
repo="$scratch/issuing"
git init -q -b main "$primary"
git -C "$primary" -c user.name=fixture -c user.email=test@example.invalid -c commit.gpgsign=false \
  -c core.hooksPath=/dev/null commit -qm base --allow-empty
git -C "$primary" worktree add -qb feature "$repo"
bash "$plugin/tests/design/fixtures/install-tooling.sh" "$repo"
cd "$repo"
url=https://github.com/example/project/issues/1
design=$'## TL;DR\n\nPublish a complete inventory.\n\n## Details\n\nCheck each input before publication.'
publish() { jq -nc --arg url "$url" --arg body "$1" '{html_url:$url,body:$body}' > "$DOC_RESPONSE"; }
gate() {
  local status=0
  jq -nc --arg cwd "$repo" --arg session "$CODEX_THREAD_ID" \
    '{tool_name:"Edit",cwd:$cwd,session_id:$session,tool_input:{file_path:"source.sh"}}' |
    bash "$plugin/.agents/hooks/preflight-design-doc.sh" > "$scratch/gate" 2>&1 || status=$?
  check_eq 'edit still requires review' "$status" 2
}
publish "$design"
bash "$fixture_cli" register "$url" >/dev/null
for _ in 1 2; do
  jq -nc --arg digest "$(printf '%s' "$design" | shasum -a 256 | awk '{print $1}')" \
    '{content_sha256:$digest,verdict:"FAIL",findings:["critical: scope: incomplete inputs"]}' |
    bash "$fixture_cli" verdict >/dev/null
done
gate
state="$repo/.agents/state/design-decision-request.json"
id="$(jq -er '.id' "$state")"
history="$TEST_ACCOUNT/.codex/history.jsonl"
rollout="$TEST_ACCOUNT/.codex/sessions/2026/12/01/rollout-2026-12-01T02-30-00-$CODEX_THREAD_ID.jsonl"
message="design-decision: $id Redesign Check the incomplete inputs again"
delivery() {
  jq -nc --arg thread "$CODEX_THREAD_ID" --arg text "$1" --argjson ts "$RECEIPT_TIME" \
    '{session_id:$thread,ts:($ts-5),text:$text}' > "$history"
  chmod 600 "$history"
  jq -nc --arg thread "$CODEX_THREAD_ID" --arg cwd "$primary" --arg text "$1" --argjson ts "$RECEIPT_TIME" '
    {type:"session_meta",payload:{id:$thread,session_id:$thread,cwd:$cwd,thread_source:"user",
       originator:"codex-tui",account_scoped:true}},
    {type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:$text}],
      internal_chat_message_metadata_passthrough:{turn_id:"t1",create_time:$ts,
        content_item_kinds:["user.text"],content_item_metadata:[{provenance:{type:"user"}}]}}},
    {type:"event_msg",payload:{type:"item_completed",thread_id:$thread,turn_id:"t1",completed_at_ms:($ts*1000),
      item:{type:"UserMessage",id:"m1",client_id:"client",content:[{type:"text",text:$text,text_elements:[]}]}}}' > "$rollout"
}
delivery "$message"
# Both records were delivered, but the old receiver only inspected the primary root.
export TEST_CLOCK="$RECEIPT_TIME"
gate
check_eq 'the original deadline expired' "$(jq -r .status "$state")" expired
recover() {
  result=0
  bash "$fixture_cli" recover-redesign "$@" > "$scratch/result" 2>&1 || result=$?
  if grep -qF 'Check the incomplete inputs again' "$scratch/result"; then bad 'reply leaked'; fi
}
reject() {
  local before
  before="$(cat "$state")"
  recover "${@:2}"
  if [[ "$result" == 2 && "$(cat "$state")" == "$before" ]]; then ok "$1"; else bad "$1"; fi
}
reject 'no command-line decision' "$message"
CODEX_THREAD_ID=01234567-89ab-7654-8000-0123456789ac reject 'foreign thread'
delivery "design-decision: $id Overrule Accept the draft"
reject 'no historical overrule'
delivery "design-decision: $id Reflect again Check this again"
reject 'no historical reflection choice'
delivery "$message"
cp "$rollout" "$scratch/original"
cp "$history" "$scratch/input"
for change in '.payload.role="assistant"' '.payload.content[0].text="wrong"' \
  '.payload.internal_chat_message_metadata_passthrough.content_item_metadata[0].provenance.type="harness"'; do
  jq -c "if .type==\"response_item\" then $change else . end" "$scratch/original" > "$rollout"
  reject "reject changed input source $change"
done
for change in '.payload.thread_id="parent"' '.payload.turn_id="wrong"' \
  '.payload.item.client_id=null' '.payload.item.content[0].text="wrong"'; do
  jq -c "if .type==\"event_msg\" then $change else . end" "$scratch/original" > "$rollout"
  reject "reject changed completion $change"
done
head -n 2 "$scratch/original" > "$rollout"
reject 'interruption before completion'
cat "$scratch/original" > "$rollout"
tail -n 2 "$scratch/original" >> "$rollout"
reject 'duplicate delivery'
cat "$scratch/original" > "$rollout"
printf '%s\n' '{"type":"event_msg","payload":{"type":"thread_rolled_back"}}' >> "$rollout"
reject 'rolled back delivery'
cat "$scratch/original" > "$rollout"
jq -c '.ts-=7200' "$scratch/input" > "$history"
reject 'input predates request'
cat "$scratch/input" "$scratch/input" > "$history"
reject 'ambiguous submission'
rm "$history"
reject 'stdin cannot replace missing submission' <<< "$message"
ln -s "$scratch/input" "$history"
reject 'symlinked submission'
rm "$history"; cp "$scratch/input" "$history"; chmod 600 "$history"
publish "$design"$'\n\nA different document.'
reject 'live design changed'
publish "$design"
recover
check_rc 'original submission matched its completed delivery' "$result" "$(cat "$scratch/result")"
check_eq 'recorded once' "$(jq -r .status "$state")" accepted
reject 'accepted delivery is never overwritten'
gate
check_eq 'the next edit consumes the missed Redesign' "$(jq -r .status "$state")" consumed
check_contains 'the old draft cannot pass after recovery' "$(cat "$scratch/gate")" 'This content already failed its audit'
reject 'consumed reply cannot be replayed'
publish "$design"$'\n\nVerify a new proposal.'
gate
check_contains 'ordinary review required for a new draft' "$(cat "$scratch/gate")" 'independent auditor'
assert_result
