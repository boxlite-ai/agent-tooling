#!/usr/bin/env bash
# Unfinished review cannot open a finding that blocks later verdicts.
set -euo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../lib/assert.sh
source "$plugin/tests/lib/assert.sh"
# shellcheck source=../../.agents/lib/verdict-audit-state.sh
source "$plugin/.agents/lib/verdict-audit-state.sh"
# shellcheck source=../../.agents/lib/audit-reflection.sh
source "$plugin/.agents/lib/audit-reflection.sh"
# shellcheck source=../../.agents/lib/audit-reflection-gate.sh
source "$plugin/.agents/lib/audit-reflection-gate.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
scratch="$(cd "$scratch" && pwd -P)"

prepare_review() {
  local input request
  context="$(jq -nc --arg root "$scratch" --arg session "$1" \
    '{repo_root:$root,session:$session,epoch:"1",branch:"main",gate:"verdict"}')"
  input="$(jq -nc --argjson offset "$2" '{binding:{branch:"main",head:("a"*40),tree_hash:("b"*40),generation:"gen"},
    snapshot:{tree:"t",transcript:[]},deadline:((now|floor)+$offset)}')"
  request="$(audit_reflection_gate "$context" prepare "" "$input")"
  id="$(jq -r .attempt_id <<<"$request")"
  history="$(jq -r .history_path <<<"$request")"
  state="$(jq -r .state_path <<<"$request")"
  cat >"$scratch/result" <<'EOF'
{"verdict":"FAIL","proof":[{"kind":"tests-pass","claim":"suite passed","method":"transcript",
"evidence":"partial trace","status":"blocked","blocker":"still tracing"}],"findings":["unfinished"],"advisories":[]}
EOF
  bash "$plugin/tests/audit/fixtures/audit-history-result.sh" "$request" "$scratch/result" bind
  jq '.history_review.coverage={reviewed:["tree"],unread:["transcript"]}' "$scratch/result" >"$scratch/unread"
  jq '.verdict="PASS" | .findings=[] | .history_review.findings=[] |
    .advisories=["Transcript review unfinished at deadline. Check test execution."] |
    .proof[0].blocker="Deadline reached before test verification"' "$scratch/unread" >"$scratch/advisory"
}

validate() {
  bash "$plugin/scripts/validate-audit-dossier.sh" verdict "$history" "$scratch/$1"
}

prepare_review active 600
jq '.proof=[]' "$scratch/unread" >"$scratch/empty"
jq '.proof += [{kind:"finding",claim:"suite skipped",method:"transcript",status:"verified",
  evidence:"log says skipped",blocker:null}]' "$scratch/unread" >"$scratch/unrelated"
jq '.history_review.findings[0].evidence=.proof[1].evidence | .findings=["suite skipped"]' \
  "$scratch/unrelated" >"$scratch/confirmed"
jq '.proof[1].kind="factual"' "$scratch/confirmed" >"$scratch/wrong-kind"
jq '.proof[1] += {status:"blocked",blocker:"incomplete"}' "$scratch/confirmed" >"$scratch/unverified"
jq '.history_review.findings += [.history_review.findings[0]+{behavior:"separate",evidence:"other"}]' \
  "$scratch/confirmed" >"$scratch/second"
for candidate in result unread empty unrelated wrong-kind unverified second; do
  if validate "$candidate" >"$scratch/out" 2>"$scratch/err"; then
    bad "accepted unsupported finding for $candidate"
  else
    check_contains "require finding proof for $candidate" "$(cat "$scratch/err")" 'verified finding'
  fi
done
if validate advisory >"$scratch/out" 2>"$scratch/err"; then
  bad 'accepted early PASS with unread transcript'
else
  ok 'unread transcript prevents early PASS'
fi
validate confirmed >/dev/null
bash "$plugin/scripts/validate-audit-dossier.sh" verdict "$history" - <"$scratch/confirmed" >/dev/null
ok 'confirmed blocker and unfinished check can coexist'
if audit_reflection_gate "$context" record "$id" "$(cat "$scratch/unread")" >"$scratch/out" 2>"$scratch/err"; then
  bad 'recorder accepted incomplete review alone'
else
  check_contains 'recorder requires proof' "$(cat "$scratch/err")" 'verified finding'
  jq -e '.registry==[] and .attempts[-1].outcome==null' "$state" >/dev/null
  audit_reflection_gate "$context" record "$id" "$(cat "$scratch/confirmed")" >/dev/null
  jq -e '.registry[0].status=="open" and .attempts[-1].outcome.verdict=="FAIL"' "$state" >/dev/null
  ok 'only the proven blocker persists'
  audit_reflection_gate "$context" record "$id" "$(cat "$scratch/confirmed")" >/dev/null
  check_eq 'idempotent delivery preserves one finding' "$(jq '.registry|length' "$state")" 1
fi

prepare_review expired -1
if validate unread >"$scratch/out" 2>"$scratch/err"; then
  bad 'accepted unsupported finding at deadline'
else
  check_contains 'deadline still requires proof of a new finding' "$(cat "$scratch/err")" 'verified finding'
fi
validate advisory >/dev/null
audit_reflection_gate "$context" record "$id" "$(cat "$scratch/advisory")" >/dev/null
jq -e --arg id "$id" '.registry==[] and (.attempts|length)==1 and .attempts[0].id==$id and
  .attempts[0].outcome.verdict=="PASS" and .attempts[0].outcome.deadline_review!=null' "$state" >/dev/null
ok 'deadline advisory completes the same attempt without creating a finding'
assert_result
