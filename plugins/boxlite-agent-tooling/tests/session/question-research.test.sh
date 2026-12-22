#!/usr/bin/env bash
# Exercise actual manifests, session epochs and public command boundaries offline.
set -euo pipefail
plugin="$(cd "$(dirname "$0")/../.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
unset CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID CLAUDE_PROJECT_DIR
export PLUGIN_ROOT="$plugin" CLAUDE_PLUGIN_ROOT="$plugin"
export VERDICT_CLASSIFIER_CMD=false VERDICT_AUDITOR_CMD=false
mkdir -p "$scratch/reader/scripts" "$scratch/reader/.agents" "$scratch/repo" "$scratch/bin"
cp "$plugin"/scripts/{question-research.sh,question-research.py,design-worker-broker.py} "$scratch/reader/scripts"
cp -R "$plugin/.agents/lib" "$scratch/reader/.agents/"
# Replace DNS and the transport process. Keep the production peer and status checks.
cat >> "$scratch/reader/scripts/design-worker-broker.py" <<'PY'

socket.getaddrinfo = lambda *a, **k: [(2, 1, 6, "", ("8.8.8.8", 443))]
PY
cat > "$scratch/bin/curl" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *'private ask'*) exit 3 ;;
  */empty) printf '8.8.8.8 200\n' >&2; exit ;;
  */redirect) printf '8.8.8.8 302\n' >&2; exit ;;
  */fail) exit 22 ;;
esac
printf 'An example project batches updates.\n'
printf '8.8.8.8 200\n' >&2
SH
chmod +x "$scratch/bin/curl"
export PATH="$scratch/bin:$PATH"
cd "$scratch/repo"
git init -q
echo '.agents/state/' > .gitignore
git add .gitignore
git -c user.email=test@example.invalid -c user.name=test commit -qm base
url=https://example.org/manual
ask='Which private ask should remain?'
valid="I recommend batches because writes are frequent, but reads lag [Guide]($url). $ask"
zh="建议批量更新，因为写入频繁，但读取会延迟 [指南]($url)。你接受延迟吗？"
reader="$scratch/reader/scripts/question-research.sh"

event() {
  jq -nc --arg id "$session" --arg cwd "$PWD" --arg event "$1" --argjson data "$2" \
    '{session_id:$id,cwd:$cwd,hook_event_name:$event} + $data'
}
prompt() {
  event UserPromptSubmit '{"prompt":"Plan how to update"}' |
    BOXLITE_HOOK_HOST="$host" bash "$plugin/.agents/hooks/cancel-verdict-audit.sh" >/dev/null
}
run_tool() {
  local cmd
  cmd="$(jq -er --arg tool "$tool" '.hooks.PreToolUse[] | select(.matcher as $m | $tool | test($m)) |
    .hooks[] | .command | select(contains("/question-research.sh"))' "$manifest")"
  event PreToolUse "$(jq -nc --arg tool "$tool" --arg key "$key" --args \
    '{tool_name:$tool,tool_input:{questions:[$ARGS.positional[] | {($key):.}]}}' "$@")" |
    bash -c "$cmd"
}
denied() {
  local rc=0
  "$@" >"$scratch/out" 2>"$scratch/err" || rc=$?
  if [[ "$rc" != 2 || -s "$scratch/out" ]] || ! grep -q 'Research before asking' "$scratch/err"; then
    cat "$scratch/err" >&2; printf 'expected denial: %s\n' "$*" >&2; exit 1
  fi
}
stop() {
  event Stop "$(jq -nc --arg text "$1" --argjson retry "$2" \
    '{last_assistant_message:$text,stop_hook_active:$retry}')" |
    BOXLITE_HOOK_HOST="$host" bash "$plugin/.agents/hooks/stop-gate.sh"
}
for tool in AskUserQuestion request_user_input request_user_input_async; do
  session="session-$tool"
  key=question
  if [[ "$tool" == AskUserQuestion ]]; then
    host=claude; manifest="$plugin/hooks/hooks.json"
    export CLAUDE_CODE_SESSION_ID="$session"
  else
    host=codex; manifest="$plugin/hooks/codex-hooks.json"
    unset CLAUDE_CODE_SESSION_ID
    export CODEX_THREAD_ID="$session"
    [[ "$tool" != request_user_input_async ]] || key=title
  fi
  prompt
  denied run_tool "$ask"
  denied run_tool "$valid"
  grep -q -- "--scope $host git-" "$scratch/err"
  "$reader" "$ask" "$url" '你接受延迟吗？' "$url" > "$scratch/read"
  grep -q 'example project' "$scratch/read"
  run_tool "$valid" "$zh" >"$scratch/out"
  [[ ! -s "$scratch/out" ]]
  original="$session"
  session="other-session"
  prompt
  denied run_tool "$valid"
  session="$original"
  denied run_tool "$valid" 'What about retries?'
  denied run_tool "$valid extra"
  denied run_tool "I recommend batches [Guide]($url). $ask"
  denied run_tool "I recommend batches because writes are frequent [Guide]($url). $ask"
  denied run_tool "$ask $valid"
  denied run_tool "$valid" "I recommend batching because it is fast, but costs memory [Guide]($url/other). $ask"
  stop "$valid" false >"$scratch/out"
  [[ "$(cat "$scratch/out")" != *'Research before asking'* ]]
  stop "$ask" false | jq -e '.decision=="block" and (.reason | contains("Research before asking"))' >/dev/null
  stop "$ask" true >"$scratch/out"
  [[ "$(cat "$scratch/out")" != *'Research before asking'* ]]
  scope="git-$(printf '%s' "$session" | git hash-object --stdin)"
  record=".agents/state/question-research-$host.json.$scope"
  if grep -F -e "$ask" -e "$url" "$record"; then exit 1; fi
  mv "$record" "$scratch/saved"
  ln -s "$scratch/saved" "$record"
  denied run_tool "$valid"
  rm "$record"
  printf 'invalid\n' >"$record"
  denied run_tool "$valid"
  mv "$scratch/saved" "$record"
  prompt
  denied run_tool "$valid"
  echo "PASS $tool requires fresh evidence per item and corrects prose once"
done
for bad in http://example.org/ https://user@example.org/ "$url?token=private" "$url#section" \
  "$url/empty" "$url/redirect" "$url/fail"; do
  if bash "$reader" "$ask" "$url" "$ask" "$bad" >"$scratch/out" 2>"$scratch/err"; then
    echo 'unexpected evidence for failed batch' >&2; exit 1
  fi
  [[ ! -s "$scratch/out" ]]
  denied run_tool "$valid"
done
echo 'PASS failed reads never publish a partial batch'

display="$(jq -er '.hooks.MessageDisplay[].hooks[].command' "$plugin/hooks/hooks.json")"
session="session-AskUserQuestion"
delta="$(event MessageDisplay '{"delta":"Starting.\n你要哪一个？\nDone.\n"}' | bash -c "$display")"
jq -e '.hookSpecificOutput.displayContent=="Starting.\n[Question withheld pending research.]\nDone.\n"' <<<"$delta" >/dev/null
event MessageDisplay '{"delta":"See https://example.org/?a=b\n> Which option?\n"}' | bash -c "$display" >"$scratch/out"
[[ ! -s "$scratch/out" ]]
echo 'PASS display preserves surrounding lines, quotes and URL queries'

# Preserve only the exact native control. A header cannot exempt a different ask.
# shellcheck source=../../.agents/lib/user-question.sh
source "$plugin/.agents/lib/user-question.sh"
card="$(user_question render "$plugin" audit/auditor-question auditor=verdict-auditor \
  keep_command_json=null override_command_json=null | jq -c 'del(.options[].command,.options[].commandLabel)')"
control() {
  event PreToolUse "$(jq -nc --argjson card "$1" '{tool_name:"AskUserQuestion",tool_input:{questions:[$card]}}')" |
    BOXLITE_HOOK_HOST=claude bash "$plugin/.agents/hooks/question-research.sh"
}
control "$card"
denied control "$(jq -c '.question="What should I do?"' <<<"$card")"
echo 'PASS native escalation retains its separate decision path'

# Even file-backed review on a long branch must fit the PR gate's recovery budget.
request='{"id":"0123456789abcdef0123456789abcdef","deadline":1790000000,"spec":{"prefix":"reviewed:","fallback":"keep-draft"}}'
instruction="$(user_question instruction "$plugin" "$request")"
review="$(user_question render "$plugin" pr/pr-review-question)"
for suffix in '' " Review body SHA-256 $(printf '%064d' 0)."; do
  ack="$(user_question render "$plugin" pr/pr-review-ack "review_question=$review$suffix" \
    'context=; the detailed diagnostic exceeded 1200 bytes')"
  bytes="$(printf '%s\n%s' "$instruction" "$ack" | wc -c)"
  if (( bytes > 1200 )); then
    printf 'FAIL timed research and review need %s bytes (limit 1200)\n' "$bytes" >&2
    exit 1
  fi
done
[[ "$instruction" == *[Rr]esearch* && "$instruction" == *recommend* ]]
[[ "$instruction" == *"reviewed: $(jq -r .id <<<"$request")"* ]]
echo 'PASS research guidance fits the typed PR acknowledgment budget'
