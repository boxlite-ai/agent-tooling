#!/usr/bin/env bash
set -euo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
scratch="$(cd "$scratch" && pwd -P)"
mkdir -p "$scratch/.agents/state"
cli="$plugin/scripts/audit-reflection-gate.sh"
session="git-$(printf '%040d' 1)"
epoch_file="$scratch/.agents/state/verdict-prompt-epoch.$session"
input='{"binding":{"head":"test"},"snapshot":{"diff":"original evidence"},"deadline":4102444800}'
for epoch in 1 2 3 4 5 6 7; do
  printf '%s\n' "$epoch" > "$epoch_file"
  context="$(jq -nc --arg root "$scratch" --arg session "$session" --arg epoch "$epoch" \
    '{repo_root:$root,session:$session,epoch:$epoch,branch:"main",gate:"verdict"}')"
  first="$(printf '%s' "$input" | bash "$cli" "$context" prepare)"
  printf '"runner unavailable"' | bash "$cli" "$context" error "$(jq -r .attempt_id <<<"$first")" >/dev/null
  second="$(printf '%s' "$input" | bash "$cli" "$context" prepare)"
  [[ ! -e "$(jq -r .history_path <<<"$first")" && -f "$(jq -r .history_path <<<"$second")" ]]
  jq -e '.attempts[0].input.snapshot.diff == "original evidence"' "$(jq -r .history_path <<<"$second")" >/dev/null
  printf '"canceled"' | bash "$cli" "$context" cancel "$(jq -r .attempt_id <<<"$second")" >/dev/null
done
histories=("$scratch/.agents/state/"audit-history-*.json)
inputs=("$scratch/.agents/state/"audit-input-*.json)
[[ ${#histories[@]} == 5 && ${#inputs[@]} == 5 ]]
printf '8\n' > "$epoch_file"
if printf '%s' "$input" | bash "$cli" "$context" prepare >"$scratch/out" 2>"$scratch/err"; then
  printf 'FAIL: revoked prompt prepared another audit\n' >&2; exit 1
fi
[[ "$(cat "$scratch/err")" == *"prompt epoch changed"* ]]
if printf '{}' | bash "$cli" "$context" record "$(jq -r .attempt_id <<<"$second")" >"$scratch/out" 2>"$scratch/err"; then
  printf 'FAIL: revoked prompt accepted a result\n' >&2; exit 1
fi
printf 'PASS: retired context/input retention and prompt revocation\n'

# Commit/push histories are keyed by their subject (#756): prompts never retire them,
# and one becomes retirable only after 5 idle hours with no open attempt.
session="git-$(printf '%040d' 2)"
printf '9\n' > "$scratch/.agents/state/verdict-prompt-epoch.$session"
subject() {  # branch -> commit context
  jq -nc --arg root "$scratch" --arg session "$session" --arg branch "$1" \
    '{repo_root:$root,session:$session,branch:$branch,gate:"commit"}'
}
age() {  # minutes path: set the file's mtime that many minutes in the past (portable)
  perl -e 'my $t = time - $ARGV[0] * 60; utime $t, $t, $ARGV[1] or exit 1' "$1" "$2"
}
history_of() {  # branch -> history path
  printf '%s' "$input" | bash "$cli" "$(subject "$1")" inspect | jq -r .state_path
}
for minutes in 900 800 700 600 500; do
  context="$(subject "idle-$minutes")"
  first="$(printf '%s' "$input" | bash "$cli" "$context" prepare)"
  printf '"runner unavailable"' | bash "$cli" "$context" error "$(jq -r .attempt_id <<<"$first")" >/dev/null
  age "$minutes" "$(history_of "idle-$minutes")"
done
printf '%s' "$input" | bash "$cli" "$(subject open)" prepare >/dev/null
age 1000 "$(history_of open)"
printf '10\n' > "$scratch/.agents/state/verdict-prompt-epoch.$session"
printf '%s' "$input" | bash "$cli" "$(subject current)" prepare >/dev/null
[[ ! -e "$(history_of idle-900)" ]] || { printf 'FAIL: oldest idle history kept\n' >&2; exit 1; }
for branch in idle-800 idle-700 idle-600 idle-500 open current; do
  [[ -f "$(history_of "$branch")" ]] || { printf 'FAIL: %s history retired\n' "$branch" >&2; exit 1; }
done
printf 'PASS: subject-keyed histories survive prompts and retire only when idle\n'
