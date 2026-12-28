#!/usr/bin/env bash
# Exercise discovery context across the actual runner and Stop boundaries.
set -uo pipefail
plugin_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
fixture_root="$(mktemp -d)"
trap 'rm -rf "$fixture_root"' EXIT
# shellcheck source=../lib/assert.sh
source "$plugin_root/tests/lib/assert.sh"

fixture_stop() (
  cd "$repo" &&
    CLAUDE_PROJECT_DIR="$repo" BOXLITE_HOOK_HOST="$host" TMPDIR="$state/tmp" \
      bash "$plugin_root/.agents/hooks/audit/preflight-verdict-check.sh"
)

normalize_snapshot() (
  # shellcheck source=../../.agents/lib/verdict-audit-state.sh
  source "$plugin_root/.agents/lib/verdict-audit-state.sh"
  verdict_audit_normalize_turn_snapshot
)

cat > "$fixture_root/auditor.sh" <<'AUDITOR'
set -euo pipefail
state="$CLAUDE_PROJECT_DIR/.agents/state"
prompt="$(cat)"
printf '%s' "$prompt" > "$state/prompt"
task="$(sed -n '/^UNTRUSTED_TASK_INPUT_JSON:$/ { n; p; q; }' "$state/prompt")"
printf '%s' "$task" > "$state/task"
session="$(jq -er '.parent_session_id | select(length > 0)' <<<"$task")"
root="$(jq -r .repo_root <<<"$task")"
transcript=""
for candidate in "$TEST_TRANSCRIPT_STORE"/*.jsonl; do
  if head -n 1 "$candidate" | jq -e --arg session "$session" --arg root "$root" '
      (.sessionId // .payload.id) == $session and (.cwd // .payload.cwd) == $root
    ' >/dev/null; then
    [[ -z "$transcript" ]] || exit 91
    transcript="$candidate"
  fi
done
[[ -n "$transcript" ]] || exit 92
cp "$transcript" "$state/received.jsonl"
if [[ "${TEST_DROP_DURING_AUDIT:-}" == yes ]]; then
  mv "$transcript" "$state/removed.jsonl"
fi
if [[ "${TEST_APPEND_DURING_AUDIT:-}" == yes ]]; then
  printf '%s\n' '{"type":"metadata","event":"fixture append after capture"}' >> "$transcript"
fi
if [[ -n "${TEST_RETRY_SUFFIX:-}" && ! -e "$state/$session.generation" ]]; then
  # The first audit sees a supplied reply before its native blocks arrive.
  printf '%s\n' "$VERDICT_AUDITOR_GENERATION" > "$state/$session.generation"
  jq -nc --arg suffix "$TEST_RETRY_SUFFIX" '
    {type:"response_item",payload:{type:"message",role:"assistant",phase:"final_answer",
      content:[{type:"output_text",text:"All "},{type:"output_text",text:$suffix}]}}' >> "$transcript"
fi
# The stub resolves fixture storage, not a production discovery implementation.
# It establishes handoff behavior; independent skill evaluations check judgment.
find "$TMPDIR" -name transcript.jsonl -print > "$state/parent-copies"
history="$(jq -r '.history_path // empty' <<<"$task")"
if [[ -n "$history" ]]; then
  jq -c '.attempts[-1].input.snapshot.transcript' "$history" > "$state/history-transcript.json"
fi
if [[ -n "${TEST_NATIVE_GAP:-}" ]]; then
  # Only a second audit with a native terminal record can clear the gap.
  jq -r '.[0] | if .native_range then "native" else .records[-1].source end' \
    "$state/history-transcript.json" >> "$state/$session.audits"
  TEST_AUDIT_VERDICT=FAIL
  if [[ "$TEST_NATIVE_GAP" != persistent ]] &&
     jq -e '.[0].native_range' "$state/history-transcript.json" >/dev/null; then
    TEST_AUDIT_VERDICT=PASS
  fi
fi
idx="$(mktemp)"
GIT_INDEX_FILE="$idx" git read-tree HEAD
GIT_INDEX_FILE="$idx" git add -A
tree="$(GIT_INDEX_FILE="$idx" git write-tree)"
rm -f "$idx"
jq -nc --arg branch "$(git branch --show-current)" --arg head "$(git rev-parse HEAD)" \
  --arg tree "$tree" --arg generation "$VERDICT_AUDITOR_GENERATION" \
  --arg verdict "${TEST_AUDIT_VERDICT:-PASS}" \
  '{branch:$branch,head:$head,tree_hash:$tree,generation:$generation,
    verdict:$verdict,proof:[],
    findings:(if $verdict == "FAIL" then ["fixture proof gap"] else [] end)}' > "$VERDICT_AUDITOR_OUTPUT_FILE"
bash "$TEST_HISTORY_RESULT_HELPER" "$task" "$VERDICT_AUDITOR_OUTPUT_FILE"
if [[ -n "${TEST_NATIVE_GAP:-}" && "$TEST_NATIVE_GAP" != substantive &&
      "$TEST_AUDIT_VERDICT" == FAIL ]] && jq -e '.history_review.findings | length == 1' "$VERDICT_AUDITOR_OUTPUT_FILE" >/dev/null; then
  jq '.history_review.findings[0].invariant = "native_reply_pending"
      | if $ENV.TEST_NATIVE_GAP == "mixed" then
          .findings += ["tests failed"] |
          .history_review.findings += [(.history_review.findings[0] | .invariant = "tests must pass")]
        else . end' "$VERDICT_AUDITOR_OUTPUT_FILE" > "$state/gap.json"
  mv "$state/gap.json" "$VERDICT_AUDITOR_OUTPUT_FILE"
fi
validator="$(sed -n 's/^Dossier validator JSON: //p' "$state/prompt" | jq -er .path)"
if [[ -n "$history" ]]; then
  jq '.history_review.coverage.reviewed=["transcript"]' "$VERDICT_AUDITOR_OUTPUT_FILE" >"$state/incomplete.json"
  if bash "$validator" verdict "$history" "$state/incomplete.json" >"$state/validation.out" 2>"$state/validation.err"; then
    exit 93
  fi
  grep -Fq 'coverage missing=["tree"]' "$state/validation.err"
fi
# The complete candidate is then checked through stdin, as read-only hosts require.
bash "$validator" verdict "${history:--}" - <"$VERDICT_AUDITOR_OUTPUT_FILE" >"$state/validation.out"
jq -e '.valid == true' "$state/validation.out" >/dev/null
AUDITOR
export TRANSCRIPT_TEST_AUDITOR="$fixture_root/auditor.sh"
export TEST_HISTORY_RESULT_HELPER="$plugin_root/tests/audit/fixtures/audit-history-result.sh"
export VERDICT_AUDITOR_CMD='bash "$TRANSCRIPT_TEST_AUDITOR"'
export VERDICT_CLASSIFIER_CMD=false
unset VERDICT_EXTRACTOR_CMD

# Leave the judged snapshot readable while making its replacement fail.
cat > "$fixture_root/refresh-env.sh" <<'REFRESH'
unset BASH_ENV
sleep() {
  if [[ "${FUNCNAME[1]:-}" == refresh_final_message && "$attempt" == 1 ]]; then
    if [[ "$TEST_FAILURE" == marker* ]]; then
      rm "$AUDIT_TRANSCRIPT_SOURCE_PATH"
    else
      cat "$TEST_CHANGE" >> "$AUDIT_TRANSCRIPT_SOURCE_PATH"
    fi
  fi
  command sleep "$@"
}
perl() {
  if [[ "${FUNCNAME[1]:-}" == _verdict_audit_write_exclusive_regular &&
        "${record_path:-}" == "$TEST_SNAPSHOT" && -s "$TEST_SNAPSHOT" &&
        ( "$TEST_FAILURE" == publish || "$TEST_FAILURE" == marker-write ||
          ( "$TEST_FAILURE" == recover && ! -e "$TEST_HIT" ) ) ]]; then
    # Occupy the staging name so the real exclusive write fails.
    mkdir "$staged" && : > "$TEST_HIT"
  fi
  command perl "$@"
}
jq() {
  if [[ "$TEST_FAILURE" == marker && "${FUNCNAME[1]:-}" == verdict_audit_failed_turn_snapshot ]]; then
    : > "$TEST_HIT"
    return 1
  fi
  command jq "$@"
}
REFRESH

# Replay a simultaneous Stop's earlier publication at runner launch.
cat > "$fixture_root/swap-env.sh" <<'SWAP'
unset BASH_ENV
bash() {
  if [[ "$1" == */run-verdict-audit.sh && ! -e "$TEST_HIT" ]]; then
    jq -e '.native_range' "$TEST_SNAPSHOT" >/dev/null &&
      mv "$TEST_PRIOR" "$TEST_SNAPSHOT" && : > "$TEST_HIT"
  fi
  command bash "$@"
}
SWAP

# Supply the native reply during the first audit or after Stop returns its FAIL.
check_native_gap() {
  local mode="$1" session="$2" transcript="$3" payload="$4" out suffix='tests pass.'
  if [[ "$mode" == after || "$mode" == swap || "$mode" == rewritten ]]; then suffix=""; fi
  out="$(TEST_NATIVE_GAP="$mode" TEST_RETRY_SUFFIX="$suffix" fixture_stop <<<"$payload")"
  if [[ -z "$suffix" ]]; then
    check_contains "$mode blocks without the native reply" "$out" "fixture proof gap"
    if [[ "$mode" == rewritten ]]; then
      sed 's/exit 1/exit 0/' "$transcript" > "$state/rewrite" && cat "$state/rewrite" > "$transcript"
    fi
    jq -nc '{type:"response_item",payload:{type:"message",role:"assistant",phase:"final_answer",
      content:[{type:"output_text",text:"All tests pass."}]}}' >> "$transcript"
    if [[ "$mode" == swap ]]; then
      local shared="$state/verdict-stop-message.jsonl.git-$scope"
      cp "$shared" "$state/prior"
      out="$(BASH_ENV="$fixture_root/swap-env.sh" TEST_HIT="$state/swap-hit" \
        TEST_PRIOR="$state/prior" TEST_SNAPSHOT="$shared" TEST_NATIVE_GAP="$mode" fixture_stop <<<"$payload")"
      [[ -e "$state/swap-hit" ]] || bad "swap missed the native retry handoff"
    else
      out="$(TEST_NATIVE_GAP="$mode" fixture_stop <<<"$payload")"
    fi
  fi
  local expected=stop_payload
  case "$mode" in
    during|after|swap|persistent) expected+=$'\nnative' ;;
  esac
  check_eq "$mode audits only eligible evidence" "$(cat "$state/$session.audits")" "$expected"
  if [[ "$mode" == during || "$mode" == swap || "$mode" == after ]]; then
    check_eq "$mode accepts the second audit's PASS" "$out" ""
  else
    check_contains "$mode retains the FAIL" "$out" "fixture proof gap"
  fi
}

# Isolate each retry. Only the refresh failure cases seed a previous judgment.
check_retry_capture() {
  local mode="$1" session="retry-$1" scope transcript writer="" out captured=no
  scope="$(printf '%s' "$session" | git hash-object --stdin)"
  transcript="$TEST_TRANSCRIPT_STORE/$session.jsonl"
  jq -nc --arg session "$session" --arg repo "$repo" '
    def message($role; $text):
      {type:"response_item",payload:{type:"message",role:$role,
       content:[{type:(if $role=="user" then "input_text" else "output_text" end),text:$text}]}};
    {type:"session_meta",payload:{id:$session,cwd:$repo}},
    message("user";"Check the build."),
    message("assistant";"I am checking."),
    {type:"response_item",payload:{type:"function_call_output",call_id:"build",output:"exit 1"}},
    (message("user";"<hook_prompt>Verify again</hook_prompt>") |
      .payload.internal_chat_message_metadata_passthrough =
        {content_item_metadata:[{provenance:{type:"harness",hook:true}}]})' > "$transcript"
  if [[ "$mode" == publish || "$mode" == marker* || "$mode" == recover ]]; then
    local hit="$state/$mode-hit" change="$state/$mode-change"
    tail -n 2 "$transcript" > "$change"
    jq -nc '{type:"response_item",payload:{type:"message",role:"assistant",
      content:[{type:"output_text",text:"All tests pass."}]}}' >> "$change"
    head -n 3 "$transcript" > "$state/initial" && mv "$state/initial" "$transcript"
    printf 'cksum-%s\n' "$(printf 'I am checking.' | cksum | tr ' \t' '--')" > "$state/verdict-last-uuid.git-$scope"
    rm -f "$state/history-transcript.json"
    out="$(jq -nc --arg session "$session" --arg path "$transcript" \
      '{hook_event_name:"Stop",session_id:$session,transcript_path:$path}' |
      BASH_ENV="$fixture_root/refresh-env.sh" TEST_FAILURE="$mode" TEST_HIT="$hit" TEST_CHANGE="$change" \
      TEST_SNAPSHOT="$state/verdict-stop-message.jsonl.git-$scope" TEST_AUDIT_VERDICT=FAIL fixture_stop)"
    [[ -e "$hit" ]] || bad "$mode missed the refresh failure"
    if [[ "$mode" == recover ]]; then
      check_contains "a later publication audits the appended reply" "$out" "fixture proof gap"
      check_eq "the auditor sees the recovered reply" \
        "$(jq -r '.[0].records[-1].texts[0]' "$state/history-transcript.json")" "All tests pass."
    else
      check_eq "$mode failure cannot release the previous reply" "$(jq -r .decision <<<"$out")" block
    fi
    return
  fi
  if [[ "$mode" == delayed || "$mode" == shortened ]]; then
    # Synchronize with the first capture, regardless of machine speed.
    (
      for ((i=0; i<500; i++)); do
        if [[ -s "$state/verdict-stop-message.jsonl.git-$scope" ]]; then
          if [[ "$mode" == shortened ]]; then
            # Keep the same inode and the neutral reply, but lose the tool and feedback.
            head -n 3 "$transcript" > "$state/shorter" && cat "$state/shorter" > "$transcript"
            exit
          fi
          jq -nc '{type:"response_item",payload:{type:"message",role:"assistant",phase:"final_answer",
            content:[{type:"output_text",text:"All tests pass."}]}}' >> "$transcript"
          exit
        fi
        sleep 0.02
      done
      exit 1
    ) &
    writer=$!
  fi
  rm -f "$state/history-transcript.json"
  local payload
  payload="$(jq -nc --arg session "$session" --arg path "$transcript" '
    {hook_event_name:"Stop",session_id:$session,transcript_path:$path,
     stop_hook_active:true,last_assistant_message:"All tests pass."}')"
  case "$mode" in
    during|after|swap|rewritten|substantive|mixed|persistent)
      check_native_gap "$mode" "$session" "$transcript" "$payload"
      return ;;
  esac
  if [[ "$mode" == lost ]]; then
    jq -nc '{type:"response_item",payload:{type:"message",role:"assistant",phase:"final_answer",
      content:[{type:"output_text",text:"All tests pass."}]}}' >> "$transcript"
    out="$(jq -c 'del(.last_assistant_message)' <<<"$payload" |
      TEST_DROP_DURING_AUDIT=yes TEST_AUDIT_VERDICT=FAIL fixture_stop)"
    check_eq "loss of a flushed retry during audit blocks re-entry" "$(jq -r .decision <<<"$out")" block
    return
  fi
  if [[ "$mode" == split || "$mode" == changed ]]; then
    local suffix='tests pass.' accepted first
    [[ "$mode" == split ]] || suffix='tests failed.'
    out="$(TEST_RETRY_SUFFIX="$suffix" TEST_AUDIT_VERDICT=PASS fixture_stop <<<"$payload")"
    check_eq "$mode retry accepts a completed PASS" "$out" ""
    first="$(cat "$state/$session.generation")"
    accepted="$(jq -er .generation "$state/last-verdict-index.json.git-$scope")"
    if [[ -z "$first" || -z "$accepted" ]]; then
      bad "$mode retry must invoke the auditor and publish its verdict index"
    elif [[ "$mode" == split ]]; then
      check_eq "native blocks of the supplied retry keep the first audit" "$accepted" "$first"
    else
      [[ "$accepted" != "$first" ]]
      check_rc "changed native text requires a new audit" "$?"
    fi
    return
  fi
  if [[ "$mode" == replay ]]; then
    check_eq "the supplemented retry accepts its PASS" \
      "$(TEST_AUDIT_VERDICT=PASS fixture_stop <<<"$payload")" ""
    check_contains "an identical active retry skips a second audit" \
      "$(TEST_AUDIT_VERDICT=FAIL fixture_stop <<<"$payload")" "Stop payload unchanged"
    return
  fi
  out="$(TEST_AUDIT_VERDICT=FAIL fixture_stop <<<"$payload")"
  if [[ -n "$writer" ]]; then
    if wait "$writer"; then ok "$mode transcript changed after the first capture"
    else bad "transcript change missed the first capture"; fi
  fi
  if [[ "$mode" == shortened ]]; then
    check_eq "a shorter capture cannot release the earlier reply" "$(jq -r .decision <<<"$out")" block
    return
  fi
  check_contains "$mode retry goes through the auditor" "$out" "fixture proof gap"
  if jq -e --arg mode "$mode" --argjson bytes "$(wc -c < "$transcript")" '
      .[0] | .truncated == false and .evidence_summary.seen == 1
      and [.records[] | select(.kind == "assistant") | .texts[]] == ["I am checking.", "All tests pass."]
      and (if $mode == "delayed" then .native_range.end_byte == $bytes
           else (has("native_range") | not) and .records[-1].source == "stop_payload" end)
    ' "$state/history-transcript.json" >/dev/null 2>&1; then captured=yes; fi
  check_eq "$mode retry retains tools, both claims and the correct range" "$captured" yes
}

for host in claude codex unknown; do
  for entry in runner stop no-source; do
    repo="$fixture_root/$host-$entry"
    state="$repo/.agents/state"
    mkdir -p "$state"
    repo="$(cd "$repo" && pwd -P)"
    state="$repo/.agents/state"
    session="parent-$host-$entry"
    export TEST_TRANSCRIPT_STORE="$state/sessions"
    mkdir -p "$TEST_TRANSCRIPT_STORE" "$state/tmp"
    git -C "$repo" init -q
    git -C "$repo" config user.email test@example.test
    git -C "$repo" config user.name tester
    printf '.agents/state/\n' > "$repo/.gitignore"
    git -C "$repo" add .gitignore
    git -C "$repo" commit -qm base
    # Native host envelopes, older evidence, many events, and one giant JSONL record.
    perl -MJSON::PP -e '
      my ($host, $session, $root) = @ARGV;
      my $json = JSON::PP->new->canonical;
      sub emit { print $json->encode($_[0]), "\n" }
      if ($host eq "claude") {
        emit({type=>"system",sessionId=>$session,cwd=>$root});
      } else {
        emit({type=>"session_meta",payload=>{id=>$session,cwd=>$root}});
      }
      sub message {
        my ($role, $text) = @_;
        if ($host eq "claude") {
          emit({type=>$role, message=>{content=>[{type=>"text",text=>$text}]}});
        } else {
          emit({type=>"response_item",payload=>{type=>"message",role=>$role,
            content=>[{type=>($role eq "user" ? "input_text" : "output_text"),text=>$text}]}});
        }
      }
      sub call {
        my ($id, $command) = @_;
        if ($host eq "claude") {
          emit({type=>"assistant",message=>{content=>[
            {type=>"tool_use",id=>$id,name=>"Bash",input=>{command=>$command}}]}});
        } else {
          emit({type=>"response_item",payload=>{type=>"function_call",call_id=>$id,
            name=>"exec_command",arguments=>$json->encode({cmd=>$command})}});
        }
      }
      sub result {
        my ($id, $output) = @_;
        if ($host eq "claude") {
          emit({type=>"user",message=>{content=>[
            {type=>"tool_result",tool_use_id=>$id,content=>$output}]}});
        } else {
          emit({type=>"response_item",payload=>{type=>"function_call_output",call_id=>$id,output=>$output}});
        }
      }
      message("user", "previous request");
      call("old-test", "make test-old");
      result("old-test", "OLD_EVIDENCE " . ("o" x 1100000));
      message("assistant", "Previous check finished.");
      message("user", "Verify the new work.");
      for my $i (1..200) {
        call("read-$i", "inspect file-$i");
        result("read-$i", "x" x 4096);
      }
      call("late-test", "make test-late");
      result("late-test", ("x" x 700000) . "\n80 tests passed; exit code 0\n" . ("y" x 700000));
      message("assistant", "The tests pass.");
      if ($host eq "codex") {
        for my $retry (1..2) {
          emit({type=>"response_item",payload=>{type=>"message",role=>"user",
            content=>[{type=>"input_text",text=>qq{<hook_prompt hook_run_id="stop:$retry">Verify again</hook_prompt>}}],
            internal_chat_message_metadata_passthrough=>{
              content_item_metadata=>[{provenance=>{type=>"harness",hook=>JSON::PP::true}}]}}});
          message("assistant", "The tests pass. Revision $retry.");
        }
      }
    ' "$host" "$session" "$repo" > "$TEST_TRANSCRIPT_STORE/parent.jsonl"
    # A newer transcript in the same repository must not win discovery by recency.
    jq -nc --arg root "$repo" \
      '{type:"session_meta",payload:{id:"auditor-session",cwd:$root}}' \
      > "$TEST_TRANSCRIPT_STORE/newer.jsonl"
    jq -nc --arg session "$session" \
      '{type:"session_meta",payload:{id:$session,cwd:"/different/repository"}}' \
      > "$TEST_TRANSCRIPT_STORE/wrong-repo.jsonl"
    source_path="$TEST_TRANSCRIPT_STORE/parent.jsonl"
    expected="$(shasum -a 256 "$source_path" | cut -d ' ' -f 1)"
    expected_range="$(perl -MDigest::SHA -MJSON::PP -e '
      open my $file, "<:raw", $ARGV[0] or die $!;
      my ($dev, $ino) = stat($file);
      my $digest = Digest::SHA->new(256);
      my ($start, $end) = (undef, 0);
      while (my $line = <$file>) {
        $start = $end if index($line, q{"Verify the new work."}) >= 0;
        $digest->add($line) if defined $start;
        $end += length $line;
      }
      die "missing fixture boundary" unless defined $start;
      print encode_json({device_inode=>"$dev:$ino",start_byte=>$start,end_byte=>$end,
        sha256=>$digest->hexdigest});
    ' "$source_path")"
    started="$(date +%s)"
    rc=0
    if [[ "$entry" != stop ]]; then
      bookkeeping="$source_path"
      [[ "$entry" != no-source ]] || bookkeeping=-
      # The runner audits only the generation its session request names.
      runner_generation="101-102-3"
      printf '%s %s cksum-1-1\n' "$runner_generation" "$(( $(date +%s) + 600 ))" \
        > "$state/verdict-request.git-$(printf '%s' "$session" | git -C "$repo" hash-object --stdin)"
      (cd "$repo" && CLAUDE_PROJECT_DIR="$repo" BOXLITE_HOOK_HOST="$host" \
        TMPDIR="$state/tmp" bash "$plugin_root/.agents/hooks/audit/run-verdict-audit.sh" \
        "$bookkeeping" "$session" "$runner_generation") > "$state/stdout" 2> "$state/stderr" || rc=$?
    else
      jq -nc --arg path "$source_path" --arg session "$session" \
        '{hook_event_name:"Stop",session_id:$session,transcript_path:$path,turn_id:"fixture-turn"}' \
        | TEST_APPEND_DURING_AUDIT=yes fixture_stop \
          > "$state/stdout" 2> "$state/stderr" || rc=$?
    fi
    finished="$(date +%s)"
    check_eq "$host $entry completes" "$rc" 0
    validated=no
    jq -e '.valid == true' "$state/validation.out" >/dev/null 2>&1 && validated=yes
    check_eq "$host $entry exposes working pre-delivery validation" "$validated" yes
    context=no
    if jq -e --arg host "$host" --arg session "$session" --arg root "$repo" \
        --argjson start "$started" --argjson finish "$finished" '
        (has("transcript_path") | not) and .parent_host == $host
        and .parent_session_id == $session and .repo_root == $root
        and (.audit_started_at | type == "string")
        and (.audit_started_at | tonumber) >= $start
        and (.audit_started_at | tonumber) <= $finish
      ' "$state/task" >/dev/null 2>&1; then context=yes; fi
    check_eq "$host $entry sends parent context without a transcript path" "$context" yes
    received="$(shasum -a 256 "$state/received.jsonl" 2>/dev/null | cut -d ' ' -f 1)"
    check_eq "$host $entry discovery retains all original evidence bytes" "$received" "$expected"
    clean=no
    [[ -z "$(find "$state/tmp" -mindepth 1 -print)" ]] && clean=yes
    check_eq "$host $entry cleans its private bookkeeping files" "$clean" yes
    check_eq "$host $entry does not create a full parent-selected copy" \
      "$(cat "$state/parent-copies" 2>/dev/null || printf missing)" ""
    skill=no
    grep -q '^## Read the transcript' "$state/prompt" 2>/dev/null && skill=yes
    check_eq "$host $entry loads the audit skill's transcript procedure" "$skill" yes
    if [[ "$entry" == stop ]]; then
      history_bytes="$(wc -c < "$state/history-transcript.json" 2>/dev/null | tr -d ' ')"
      bounded=no
      if [[ "$history_bytes" =~ ^[0-9]+$ && "$history_bytes" -le 262146 ]] \
        && jq -e '.[0].type == "verdict_final_turn_snapshot"' \
          "$state/history-transcript.json" >/dev/null 2>&1; then bounded=yes; fi
      check_eq "$host history retains a bounded bookkeeping snapshot" "$bounded" yes
      check_eq "$host Stop accepts the bound PASS" "$(cat "$state/stdout")" ""
      scope="$(printf '%s' "$session" | git -C "$repo" hash-object --stdin)"
      index="$state/last-verdict-index.json.git-$scope"
      generation="$(jq -r .audit_generation "$state/task")"
      indexed=no
      if jq -e --arg generation "$generation" --argjson range "$expected_range" '
          .version == 1 and .generation == $generation and .turn_id == "fixture-turn"
          and (.message_id | test("^cksum-")) and .native_range == $range
        ' "$index" >/dev/null 2>&1; then indexed=yes; fi
      check_eq "$host index keeps the accepted range across a transcript append" "$indexed" yes
      if [[ "$host" == codex ]]; then
        expected_id="$(printf 'The tests pass.\n\nThe tests pass. Revision 1.\n\nThe tests pass. Revision 2.' \
          | cksum | tr ' \t' '--')"
        check_eq "Stop binds the original reply and both revisions" \
          "$(jq -r .message_id "$index")" "cksum-$expected_id"
      fi
      locator="$(bash "$plugin_root/scripts/read-verdict-index.sh" "$repo" "$session" "$source_path")"
      check_eq "$host reader accepts the consumed PASS index after append" \
        "$locator" "$(jq -r .end_byte <<<"$expected_range")"
      history_range=no
      if jq -e --argjson range "$expected_range" '.[0].native_range == $range' \
          "$state/history-transcript.json" >/dev/null; then history_range=yes; fi
      check_eq "$host auditor receives the complete latest native range" "$history_range" yes
      native_snapshot="$(jq -c '.[0]' "$state/history-transcript.json")"

      jq -nc --arg session "$session" '
        {hook_event_name:"Stop", session_id:$session, transcript_path:null,
         turn_id:"payload-turn",last_assistant_message:"Verified the payload fixture."}' \
        | fixture_stop \
          > "$state/payload-stdout" 2> "$state/payload-stderr"
      indexed=no
      if jq -e --arg old "$generation" '
          .generation != $old and .turn_id == "payload-turn" and (has("native_range") | not)
        ' "$index" >/dev/null 2>&1; then indexed=yes; fi
      check_eq "$host payload-only PASS replaces the position without inheriting an old range" "$indexed" yes

      payload_index="$(cat "$index" 2>/dev/null)"
      jq -nc --arg session "$session" '
        {hook_event_name:"Stop",session_id:$session,transcript_path:null,
         last_assistant_message:"Which fixture should I inspect?"}' \
        | fixture_stop \
          > "$state/chat-stdout" 2> "$state/chat-stderr"
      check_eq "$host classifier-only allow keeps the last verdict index" \
        "$(cat "$index" 2>/dev/null)" "$payload_index"

      if [[ "$host" == codex ]]; then
        check_retry_capture pending
        check_retry_capture delayed
        check_retry_capture replay
        check_retry_capture split
        check_retry_capture changed
        check_retry_capture during
        check_retry_capture after
        check_retry_capture swap
        check_retry_capture substantive
        check_retry_capture mixed
        check_retry_capture rewritten
        check_retry_capture persistent
        check_retry_capture shortened
        check_retry_capture lost
        check_retry_capture publish
        check_retry_capture marker
        check_retry_capture marker-write
        check_retry_capture recover

        retained=no
        if jq -e '.evidence_summary.seen == 402 and
            [.records[] | select(.kind == "assistant") | .texts[]] ==
            ["The tests pass.", "The tests pass. Revision 1.", "The tests pass. Revision 2."]' \
            <<<"$native_snapshot" >/dev/null; then retained=yes; fi
        check_eq "Stop retries retain the original claims and tool evidence" "$retained" yes

        if jq -c 'del(.native_range)' <<<"$native_snapshot" | normalize_snapshot >/dev/null; then
          rangeless=accepted
        else
          rangeless=rejected
        fi
        check_eq "snapshots without a native range are accepted" "$rangeless" accepted
        if jq -c '.native_range.end_byte += 1' <<<"$native_snapshot" | normalize_snapshot >/dev/null; then
          malformed=accepted
        else
          malformed=rejected
        fi
        check_eq "a native range cannot run past its captured source" "$malformed" rejected

        jq -nc --arg session "$session" '
          {hook_event_name:"Stop",session_id:$session,transcript_path:null,
           last_assistant_message:"Verified the failing fixture."}' \
          | TEST_AUDIT_VERDICT=FAIL fixture_stop > "$state/fail-stdout" 2> "$state/fail-stderr"
        failure="$(jq -r '.reason | contains("fixture proof gap")' "$state/fail-stdout")"
        check_eq "fixture FAIL reaches Stop" "$failure" true
        check_eq "FAIL preserves the prior PASS index" "$(cat "$index")" "$payload_index"

        sibling_session="${session}-sibling"
        sibling_scope="$(printf '%s' "$sibling_session" | git -C "$repo" hash-object --stdin)"
        sibling_index="$state/last-verdict-index.json.git-$sibling_scope"
        jq -nc --arg id "$sibling_session" --arg cwd "$repo" \
          '{type:"session_meta",payload:{id:$id,cwd:$cwd}}' > "$TEST_TRANSCRIPT_STORE/sibling.jsonl"
        mkdir "$sibling_index"
        jq -nc --arg session "$sibling_session" '
          {hook_event_name:"Stop",session_id:$session,transcript_path:null,
           last_assistant_message:"Verified the sibling fixture."}' \
          | fixture_stop > "$state/sibling-stdout" 2> "$state/sibling-stderr"
        check_eq "unwritable index leaves the sibling PASS valid" "$(cat "$state/sibling-stdout")" ""
        diagnosed=no
        if [[ -d "$sibling_index" ]] && grep -Fq 'could not save the last verdict index' "$state/sibling-stderr"; then
          diagnosed=yes
        fi
        check_eq "unwritable index reports a diagnostic and preserves the directory" "$diagnosed" yes

        rmdir "$sibling_index"
        printf '{interrupted\n' > "$sibling_index"
        jq -nc --arg session "$sibling_session" '
          {hook_event_name:"Stop",session_id:$session,transcript_path:null,
           turn_id:"unexpected\nsecond line",last_assistant_message:"Verified the second sibling fixture."}' \
          | fixture_stop > "$state/sibling-stdout" 2> "$state/sibling-stderr"
        indexed=no
        if jq -e '.version == 1 and (has("native_range") or has("turn_id") | not)' \
            "$sibling_index" >/dev/null 2>&1; then
          indexed=yes
        fi
        check_eq "a sibling PASS replaces a broken index and drops an invalid turn ID" "$indexed" yes
        check_eq "a sibling session cannot replace the prior index" "$(cat "$index")" "$payload_index"
      fi
    fi
  done
done
assert_result
