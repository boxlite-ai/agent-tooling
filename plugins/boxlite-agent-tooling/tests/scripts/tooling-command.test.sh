#!/usr/bin/env bash
# Tests the bounded command runner: a command may use the time left before its
# phase deadline, the deadline stops a hung command and its descendants, and the
# optional per-command override still caps each command.
set -uo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../../.agents/lib/tooling-command.sh
source "$PLUGIN_ROOT/.agents/lib/tooling-command.sh"
TMP="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf -- "$TMP"' EXIT

pass=0
fail=0
check() { # description, failure detail, condition command...
  local description="$1" detail="$2"
  shift 2
  if "$@"; then pass=$((pass + 1)); printf '  PASS  %s\n' "$description"
  else fail=$((fail + 1)); printf '  FAIL  %s (%s)\n' "$description" "$detail"; fi
}

run_bounded() { # seconds until deadline, command...
  local deadline=$(( $(date +%s) + $1 )) started
  shift
  started="$(date +%s)"
  tooling_command "$deadline" "$@" 2> "$TMP/err"
  status=$?
  elapsed=$(( $(date +%s) - started ))
}
ended() { # expected status, most seconds allowed
  [[ "$status" == "$1" ]] && (( elapsed <= $2 ))
}
failed_with() { # expected status, stderr pattern
  [[ "$status" == "$1" ]] && grep -q "$2" "$TMP/err"
}
stopped() { # pid file
  ! kill -0 "$(cat "$1")" 2>/dev/null
}

echo "## Phase deadline bounds each command"
unset AGENT_TOOLING_COMMAND_TIMEOUT_SECONDS
run_bounded 40 sleep 31
check "a command longer than 30 seconds finishes before the deadline" \
  "status=$status elapsed=$elapsed $(cat "$TMP/err")" ended 0 40

run_bounded 1 bash -c 'sleep 5 & printf "%s\n" "$!" > "$0"; wait' "$TMP/child"
check "the deadline stops a hung command" "status=$status elapsed=$elapsed" ended 124 2
check "the deadline stops the command's descendants" "child $(cat "$TMP/child") remains" stopped "$TMP/child"

echo "## Optional override caps each command"
AGENT_TOOLING_COMMAND_TIMEOUT_SECONDS=1 run_bounded 10 sleep 5
check "the override stops a command before the deadline" "status=$status elapsed=$elapsed" ended 124 2

AGENT_TOOLING_COMMAND_TIMEOUT_SECONDS=31 run_bounded 10 true
check "an override above 30 seconds is rejected" "status=$status $(cat "$TMP/err")" \
  failed_with 2 'invalid command deadline or timeout'

run_bounded 0 true
check "an expired deadline runs nothing" "status=$status $(cat "$TMP/err")" failed_with 124 'deadline exceeded'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 ))
