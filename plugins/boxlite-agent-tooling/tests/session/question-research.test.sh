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
cd -P "$scratch/repo"
git init -q
echo '.agents/state/' > .gitignore
git add .gitignore
git -c user.email=test@example.invalid -c user.name=test commit -qm base
url=https://example.org/manual
ask='Which private ask should remain?'
valid="Recommendation — Batch writes | Why — Writes are frequent | Trade-off — Reads may lag | Source — [Guide]($url) | Question — $ask"
display="$(jq -er '.hooks.MessageDisplay[].hooks[].command' "$plugin/hooks/hooks.json")"
fixture_reader="$scratch/reader/scripts/question-research.sh"

event() {
  jq -nc --arg id "$session" --arg cwd "$PWD" --arg event "$1" --argjson data "$2" \
    '{session_id:$id,cwd:$cwd,hook_event_name:$event} + $data'
}
prompt() {
  event UserPromptSubmit '{"prompt":"Plan how to update"}' |
    BOXLITE_HOOK_HOST="$host" bash "$plugin/.agents/hooks/cancel-verdict-audit.sh" >/dev/null
}
send_call() {
  local cmd
  cmd="$(jq -er --arg tool "$tool" '.hooks.PreToolUse[] | select(.matcher as $m | $tool | test($m)) |
    .hooks[] | .command | select(contains("/question-research.sh"))' "$manifest")"
  event PreToolUse "$(jq -nc --arg tool "$tool" --argjson input "$1" \
    '{tool_name:$tool,tool_use_id:"call_review",tool_input:$input}')" |
    bash -c "$cmd"
}
run_tool() {
  send_call "$(jq -nc --arg key "$key" --args '{questions:[$ARGS.positional[] | {($key):.}]}' "$@")"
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
  grep -q '^## Research before asking$' "$scratch/err"
  grep -q '^### Research$' "$scratch/err"
  grep -Fq 'boxlite-research' "$scratch/err"
  grep -q '^### Response$' "$scratch/err"
  grep -q '^### Missing evidence$' "$scratch/err"
  # One response template must work across all three routes.
  template="$(awk '/^```text$/ {show=1; next} /^```$/ {show=0} show' "$scratch/err")"
  if [[ "$template" != 'Recommendation — '* || "$template" == *$'\n'* ]]; then
    echo 'FAIL expected a single English response template' >&2
    exit 1
  fi
  "$fixture_reader" "$ask" "$url" 'Exact ask?' "$url" 'Allow a | b?' "$url" > "$scratch/read"
  grep -q 'example project' "$scratch/read"
  run_tool "$valid" >"$scratch/out"
  [[ ! -s "$scratch/out" ]]
  run_tool "${template/URL/$url}" "${valid%"$ask"}Allow a | b?"
  original="$session"
  session="other-session"
  prompt
  denied run_tool "$valid"
  session="$original"
  denied run_tool "$valid" 'What about retries?'
  denied run_tool "$valid extra"
  denied run_tool "I recommend batches because writes are frequent, but reads lag [Guide]($url). $ask"
  denied run_tool "${valid/Batch writes/ }"
  denied run_tool "${valid/Writes are frequent/ }"
  denied run_tool "${valid/Reads may lag/ }"
  denied run_tool "${valid/Why — Writes are frequent | /}"
  denied run_tool "${valid/Why — Writes are frequent | Trade-off — Reads may lag/Trade-off — Reads may lag | Why — Writes are frequent}"
  denied run_tool "${valid/Trade-off/Why}"
  denied run_tool "${valid/Why/Reason}"
  denied run_tool "${valid/Guide/ }"
  denied run_tool "${valid/Source — /Source — extra }"
  denied run_tool "${valid/Question — /}"
  denied run_tool "${valid/ | Why/$'\n'Why}"
  denied run_tool "$ask $valid"
  denied run_tool "$valid" "${valid/manual/manual2}"
  if [[ "$host" == claude ]]; then
    event MessageDisplay "$(jq -nc --arg line "$valid" '{delta:($line + "\n")}')" | bash -c "$display" >"$scratch/out"
    [[ ! -s "$scratch/out" ]]
  fi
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
  if bash "$fixture_reader" "$ask" "$url" "$ask" "$bad" >"$scratch/out" 2>"$scratch/err"; then
    echo 'unexpected evidence for failed batch' >&2; exit 1
  fi
  [[ ! -s "$scratch/out" ]]
  denied run_tool "$valid"
done
echo 'PASS failed reads never publish a partial batch'

# Check the published line against both the field parser and Stop's writing limits.
example="$(sed -n 's/^> \(Recommendation — .*\)$/\1/p' "$plugin/docs/timed-confirmations.md")"
example_url="${example#*](}"
"$fixture_reader" "${example##*Question — }" "${example_url%%)*}" >/dev/null
run_tool "$example"
stop "$example" false >"$scratch/out"
if grep -qE 'Structure limits broken|Research before asking' "$scratch/out"; then
  cat "$scratch/out" >&2
  exit 1
fi
echo 'PASS documented question meets the field and writing requirements'

session="session-AskUserQuestion"
delta="$(event MessageDisplay '{"delta":"Starting.\nWhich option\uff1f\nDone.\n"}' | bash -c "$display")"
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

# Research must pass before Claude can reserve the one available review call.
export BOXLITE_CLAUDE_LOCAL_TIMED_PROMPTS=1 CLAUDE_AFK_TIMEOUT_MS=300000
state="$PWD/.agents/state/pr-review-request.json"
review="$(user_question render "$plugin" pr/pr-review-question)"
for host in claude codex; do
  session="review-$host"
  if [[ "$host" == claude ]]; then
    tool=AskUserQuestion; manifest="$plugin/hooks/hooks.json"
    unset CODEX_THREAD_ID
    export CLAUDE_CODE_SESSION_ID="$session"
  else
    tool=request_user_input_async; manifest="$plugin/hooks/codex-hooks.json"
    unset CLAUDE_CODE_SESSION_ID
    export CODEX_THREAD_ID="$session"
  fi
  prompt
  spec="$(jq -nc --arg root "$PWD" --arg session "$session" --arg head "$(git rev-parse HEAD)" \
    --arg branch "$(git branch --show-current)" '{prefix:"pr-review:",fallback:"keep-draft",
      binding:{root:$root,session:$session,head:$head,branch:$branch}}')"
  request="$(bash "$plugin/scripts/timed-user-prompt.sh" request "$state" "$spec")"
  instruction="$(BOXLITE_HOOK_HOST="$host" user_question instruction "$plugin" "$request")"
  card="$(sed -n 's/^[^{]*\({"questions":.*}\)$/\1/p' <<<"$instruction")"
  denied send_call "$card"
  jq -e '.status=="pending" and (has("review_tool")|not)' "$state" >/dev/null
  title="$(jq -er '.questions[0] | .question // .title' <<<"$card")"
  if [[ "$title" != *' | Question — '* ]]; then echo "FAIL $host review lacks research fields"; exit 1; fi
  source_url="${title#*](}"
  "$fixture_reader" "${title##*Question — }" "${source_url%%)*}" >/dev/null
  send_call "$card"
  jq -e --arg host "$host" '.status=="pending" and
    (if $host=="claude" then .review_tool=="call_review" else has("review_tool")|not end)' "$state" >/dev/null
  rm "$state"

  # Even a file-backed review on a long branch must fit the recovery budget.
  ack="$(user_question render "$plugin" pr/pr-review-ack "review_question=$review Review body SHA-256 $(printf '%064d' 0)." \
    'context=; the detailed diagnostic exceeded 1200 bytes')"
  bytes="$(printf '%s\n%s' "$instruction" "$ack" | wc -c)"
  if (( bytes > 1200 )); then
    printf 'FAIL timed research and review need %s bytes (limit 1200)\n' "$bytes" >&2
    exit 1
  fi
  [[ "$instruction" == *'boxlite-research'* ]]
  echo "PASS $host review requires a source read, preserves approval and fits the recovery budget"
done
