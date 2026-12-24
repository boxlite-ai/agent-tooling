#!/usr/bin/env bash
# Source-only. Deadlines for ordinary research-backed questions, one record file per session.
# Requires jq, date, verdict-audit-state.sh and timed-user-prompt.sh for the shared lock.
# shellcheck source-path=SCRIPTDIR

ordinary_question_path() { # checkout, hashed session -> record path
  local root
  [[ "$2" =~ ^git-[0-9a-f]{40}([0-9a-f]{24})?$ ]] || return 2
  root="$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)" || return 2
  [[ -d "$root/.agents/state" && ! -L "$root/.agents" && ! -L "$root/.agents/state" ]] || return 2
  verdict_audit_state_path "$root/.agents/state/ordinary-questions.json" "$2"
}

# add JSON-array-of-{question,recommendation} | answer | card JSON-{answered,timed_out} | due
ordinary_question() { # operation path [argument] -> JSON result on stdout
  timed_user_prompt_locked "$2" _ordinary_question_transition "$@"
}

_ordinary_question_transition() { # same arguments; lock already held
  local operation="$1" path="$2" argument="${3:-null}" record='{"version":1,"entries":[]}' now result
  now="$(date -u +%s)" || return 2
  if [[ -e "$path" || -L "$path" ]]; then
    record="$(verdict_audit_read_regular_state "$path" 65536 json)" || {
      printf 'ordinary-question: cannot read %s\n' "$path" >&2; return 2; }
    record="${record#*$'\n'}"
  fi
  result="$(jq -ce --arg op "$operation" --argjson arg "$argument" --argjson now "$now" '
    def line: type == "string" and length > 0 and utf8bytelength <= 4096
      and (explode | all(. >= 32 and . != 127));
    def entry: type == "object" and (keys == ["deadline","question","recommendation","status"])
      and (.question | line) and (.recommendation | line)
      and (.deadline | type == "number" and . >= 0 and floor == .)
      and (.status | IN("pending","answered","applied"));
    def asked: map(select(type == "object" and (.question | line) and (.recommendation | line))
      | {question, recommendation});
    def close($names; $status): map(if .status == "pending" and (.question | IN($names[]))
      then .status = $status else . end);
    if (type == "object" and keys == ["entries","version"] and .version == 1
        and (.entries | type == "array" and length <= 32 and all(entry))) | not
    then error("invalid ordinary question record") else . end |
    if $op == "add" then
      ($arg | if type == "array" then asked else error("expected questions") end) as $new |
      {record:(reduce $new[] as $q (.;
        if any(.entries[]; .question == $q.question and .recommendation == $q.recommendation
            and (.status | IN("pending","applied"))) then .
        else .entries = ([.entries[] | select(.question != $q.question)]
          + [$q + {deadline:($now + 300), status:"pending"}]) end) | .entries |= .[-32:]),
       result:null}
    elif $op == "answer" then
      {record:(.entries |= map(if .status | IN("pending","applied") then .status = "answered" else . end)),
       result:null}
    elif $op == "card" then
      ($arg.answered // [] | map(strings)) as $answered | ($arg.timed_out // [] | map(strings)) as $timed |
      (.entries | map(select(.status == "pending" and (.question | IN($timed[]))))) as $applied |
      {record:(.entries |= (close($answered; "answered") | close($timed; "applied"))), result:{applied:$applied}}
    elif $op == "due" then
      (.entries | map(select(.status == "pending" and .deadline <= $now))) as $applied |
      (.entries | map(if .status == "pending" and .deadline <= $now then .status = "applied" else . end)) as $next |
      {record:(.entries = $next),
       result:{applied:$applied, pending:($next | map(select(.status == "pending")))}}
    else error("unknown ordinary question operation") end
  ' <<<"$record")" || return 2
  jq -c .record <<<"$result" | verdict_audit_write_atomic "$path" || return 2
  jq -c .result <<<"$result"
}
