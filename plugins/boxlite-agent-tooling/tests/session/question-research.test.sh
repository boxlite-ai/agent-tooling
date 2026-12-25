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
# The reader leaves name lookup to curl, so any Python lookup fails the test. Reserved-address DNS
# answers cannot block a read. The fake curl records its call and, like curl 7.74, supports
# no write-out variables newer than the stream and status ones.
cat >> "$scratch/reader/scripts/design-worker-broker.py" <<'PY'

def _no_lookup(*a, **k):
    raise OSError("question research must not resolve names")
socket.getaddrinfo = _no_lookup
PY
cat > "$scratch/bin/curl" <<'SH'
#!/usr/bin/env bash
{ printf '%s\n' "$@"; env; } > "${0%/*}/../curl-call"
call="$*"
while [[ $# -gt 0 && "$1" != --write-out ]]; do shift; done
format="${2-}" stream='%{stderr}' code='%{http_code}'
finish() { # HTTP status, exit code
  format="${format//"$stream"/}"
  format="${format//"$code"/$1}"
  while [[ "$format" =~ %\{([a-z_]+)\} ]]; do
    echo "curl: unknown --write-out variable: '${BASH_REMATCH[1]}'" >&2
    format="${format//"${BASH_REMATCH[0]}"/}"
  done
  printf '%s' "$format" >&2
  exit "$2"
}
case "$call" in
  *'private ask'*) exit 3 ;;
  */empty) finish 200 0 ;;
  */redirect) finish 302 0 ;;
  */fail) echo 'curl: (22) The requested URL returned error: 404' >&2; finish 404 22 ;;
  */slow) echo 'curl: (28) Operation timed out after 5001 milliseconds' >&2; finish 000 28 ;;
  */large) echo 'curl: (63) Exceeded the maximum allowed file size (65536)' >&2; finish 200 63 ;;
  */silent) printf 'partial page\n'; finish 200 18 ;;
  */killed) kill -KILL $$ ;;
  */untrusted) cat >&2 <<'ERR'
curl: (60) SSL certificate problem: self-signed certificate
More details here: https://curl.se/docs/sslcerts.html

curl failed to verify the legitimacy of the server and therefore could not
establish a secure connection to it. To learn more about this situation and
how to fix it, please visit the webpage mentioned above.
ERR
    finish 000 60 ;;
esac
printf 'An example project batches updates.\n'
finish 200 0
SH
chmod +x "$scratch/bin/curl"
export PATH="$scratch/bin:$PATH" CURL_CALL="$scratch/curl-call"
export https_proxy=http://proxy.example:7890 SSL_CERT_FILE=/etc/ssl/custom.pem UNRELATED_SECRET=keep-out
export SystemRoot='C:\Windows' WINDIR='C:\Windows'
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
decision() {
  jq -nc --arg key "$key" --args '
    def options($name):
      [[$name+" (Recommended)", "Fewer writes", "Slower reads"],
       ["Write immediately", "Fast reads", "More writes"],
       ["Queue work", "Less waiting", "More state"]] |
      map(.[0] as $label | ("Pro — " + .[1] + " | Con — " + .[2]) as $description |
        if $key=="title" then $label+" | "+$description else {label:$label,description:$description} end);
    {questions:[$ARGS.positional[] | . as $line |
      {($key):$line, options:options($line | split(" | ")[0] | sub("^Recommendation — "; ""))}]}' "$@"
}
run_tool() { send_call "$(decision "$@")"; }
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
# Cards need the launcher timer and flagged questions; Codex uses the async tool.
for tool in AskUserQuestion request_user_input_async; do
  session="session-$tool"
  key=question
  flag=()
  if [[ "$tool" == AskUserQuestion ]]; then
    host=claude; manifest="$plugin/hooks/hooks.json"; flag=(--ordinary)
    export CLAUDE_CODE_SESSION_ID="$session" BOXLITE_CLAUDE_LOCAL_TIMED_PROMPTS=1 CLAUDE_AFK_TIMEOUT_MS=300000
  else
    unset BOXLITE_CLAUDE_LOCAL_TIMED_PROMPTS CLAUDE_AFK_TIMEOUT_MS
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
  "$fixture_reader" ${flag[@]+"${flag[@]}"} "$ask" "$url" ${flag[@]+"${flag[@]}"} 'Exact ask?' "$url" \
    ${flag[@]+"${flag[@]}"} 'Allow a | b?' "$url" > "$scratch/read"
  grep -q 'example project' "$scratch/read"
  run_tool "$valid" >"$scratch/out"
  [[ ! -s "$scratch/out" ]]
  run_tool "${template/URL/$url}" "${valid%"$ask"}Allow a | b?"
  run_tool "${valid/Writes are frequent/Matches the recommended default.}"
  pair="$(decision "$valid" "$valid")"
  for mutation in 'del(.options)' '.options |= .[:2]' '.options += [.options[1]]' \
    '.options[2]=.options[1]' '.options |= reverse' '.options[1]=null' \
    'walk(if type=="string" then sub("Write immediately";"batch WRITES") else . end)' \
    'walk(if type=="string" then sub("Write immediately";"Write immediately (Recommended)") else . end)' \
    'walk(if type=="string" then sub("Fast reads";"Fast reads (recommended)") else . end)' \
    'walk(if type=="string" then sub("More state";"More state (Recommended)") else . end)' \
    'walk(if type=="string" then sub("Fast reads";" ") else . end)' \
    'walk(if type=="string" then sub("More state";" ") else . end)'; do
    denied send_call "$(jq -c ".questions[1] |= ($mutation)" <<<"$pair")"
  done
  denied run_tool "${valid/Why — Writes are frequent/Why — }"
  denied run_tool "${valid/Writes are frequent/Fewer writes.}"
  repeated="${valid/Writes are frequent/Reads may lag.}"
  denied run_tool "$repeated"
  denied run_tool "${valid/Writes are frequent/READS  may lag.}"
  denied run_tool "${valid/Reads may lag/Reads may lag (Recommended)}"
  denied send_call "$(jq --arg key "$key" '.questions[1][$key] |= sub("Batch writes";"Queue work")' <<<"$pair")"
  denied send_call "$(jq '.questions[0].multiSelect=true' <<<"$pair")"
  echo "PASS $tool checks both sides of three choices and one matching recommendation per question"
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
  table='| Option | Pro | Con |
| --- | --- | --- |
| Batch writes (Recommended) | Fewer writes | Slower reads |
| Write immediately | Fast reads | More writes |
| Queue work | Less waiting | More state |'
  stop "$table"$'\n\n'"$valid" false >"$scratch/out"
  [[ "$(cat "$scratch/out")" != *'Research before asking'* ]]
  for malformed in '' "${table/More state/ }" "${table/Fast reads/ }" "${table/ (Recommended)/}" \
      "${table/More state/More state (Recommended)}" "${table/Fast reads/Fast reads (recommended)}" \
      "${table/Queue work/Queue work (Recommended)}" "${table/Queue work/Write immediately}"; do
    stop "$malformed"$'\n\n'"$valid" false | jq -e '.decision=="block" and (.reason|contains("Research before asking"))' >/dev/null
  done
  stop "$table"$'\n\n'"$repeated" false | jq -e '.decision=="block" and (.reason|contains("Research before asking"))' >/dev/null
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

# Each failure names curl's own cause, and the kept limits reach curl.
reads_fail_with() {
  rm -f "$CURL_CALL"
  if bash "$fixture_reader" "$ask" "$1" >/dev/null 2>"$scratch/err"; then
    echo "unexpected evidence for $1" >&2; exit 1
  fi
  grep -qF "public read failed: $2" "$scratch/err" || { cat "$scratch/err" >&2; exit 1; }
}
reads_fail_with "$url/redirect" 'HTTP 302'
reads_fail_with "$url/fail" 'curl: (22) The requested URL returned error: 404'
reads_fail_with "$url/slow" 'curl: (28) Operation timed out'
reads_fail_with "$url/large" 'curl: (63) Exceeded the maximum allowed file size'
reads_fail_with "$url/untrusted" 'curl: (60) SSL certificate problem: self-signed certificate'
# A failed exit refuses the page even with a 200 status and no error line.
reads_fail_with "$url/silent" 'curl exit 18'
reads_fail_with "$url/killed" 'curl exit -9'
reads_fail_with https://example.org/owner@example.com 'private identifier or ambiguous locator'
[[ ! -e "$CURL_CALL" ]]
echo 'PASS failed reads name their cause and private locators never reach curl'

bash "$fixture_reader" "$ask" "$url" >/dev/null
for flag in --disable --fail =https --max-redirs --max-time --max-filesize \
  https_proxy=http://proxy.example:7890 SSL_CERT_FILE=/etc/ssl/custom.pem \
  'SystemRoot=C:\Windows' 'WINDIR=C:\Windows'; do
  grep -qxF -- "$flag" "$CURL_CALL" || { echo "curl missed $flag" >&2; exit 1; }
done
grep -qx -- 65536 "$CURL_CALL"
if grep -qE -- '^(--resolve|--noproxy|--proxy|UNRELATED_SECRET=)' "$CURL_CALL"; then
  echo 'curl received pinning, a proxy override or an unrelated variable' >&2; exit 1
fi
echo 'PASS reads use the local resolver and proxy with the kept limits'

# Check the published line against both the field parser and Stop's writing limits.
example="$(sed -n 's/^> \(Recommendation — .*\)$/\1/p' "$plugin/docs/timed-confirmations.md")"
comparison="$(sed -n '/^| Option | Pro | Con |$/,/^$/p' "$plugin/docs/timed-confirmations.md")"
example_url="${example#*](}"
"$fixture_reader" "${example##*Question — }" "${example_url%%)*}" >/dev/null
run_tool "$example"
stop "$comparison"$'\n\n'"$example" false >"$scratch/out"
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
fixed="$(user_question fixed-asks "$plugin")"
for ask in 'Should this PR stay whole or be split?' 'How should the Git audit continue?' \
  'The design audit stopped. How should it continue?' 'Do you want to skip the compatibility gate?'; do
  grep -Fxq "$ask" <<<"$fixed"
done
line="${valid%Question — *}Question — $ask"
session="session-request_user_input_async"
stop "$line" false | jq -e '.decision=="block" and (.reason|contains("Research before asking"))' >/dev/null
"$fixture_reader" "$ask" "$url" >/dev/null
stop "$line" false >"$scratch/out"
[[ "$(cat "$scratch/out")" != *'Research before asking'* ]]
echo 'PASS fixed typed questions keep their own choices and still require research'
session="session-AskUserQuestion"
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
      binding:{repo:$root,session:$session,head:$head,branch:$branch}}')"
  request="$(bash "$plugin/scripts/timed-user-prompt.sh" request "$state" "$spec")"
  instruction="$(BOXLITE_HOOK_HOST="$host" user_question instruction "$plugin" "$request")"
  card="$(sed -n 's/^[^{]*\({"questions":.*}\)$/\1/p' <<<"$instruction")"
  denied send_call "$card"
  jq -e '.status=="pending" and (has("review_tool")|not)' "$state" >/dev/null
  title="$(jq -er '.questions[0] | .question // .title' <<<"$card")"
  if [[ "$title" != *' | Question — '* ]]; then echo "FAIL $host review lacks research fields"; exit 1; fi
  source_url="${title#*](}"
  "$fixture_reader" "${title##*Question — }" "${source_url%%)*}" >/dev/null
  denied send_call "$(jq '.questions[0].options |= reverse' <<<"$card")"
  stop "$title" false >"$scratch/out"
  [[ "$(cat "$scratch/out")" != *'Research before asking'* ]]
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
