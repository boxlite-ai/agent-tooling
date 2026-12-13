#!/usr/bin/env bash
# Stop only the PR watchers a fixture started. Each branch lock names its owner
# by PID and process start token, so concurrent suites and unrelated watchers
# that share the plugin path or branch name are never signaled.
# Callers source .agents/lib/pr-watch-state.sh and verdict-audit-state.sh first.

stop_fixture_watchers() {  # state-directory
  local lock owner pid token deadline
  for lock in "$1"/*.lock; do
    [[ -d "$lock" ]] || continue
    owner="$(pr_watch_owner_read "$lock" 2>/dev/null)" || continue
    IFS=$'\t' read -r pid _ _ <<<"$owner"
    # A fixture may stand in for the producer with its own PID.
    [[ "$pid" =~ ^[1-9][0-9]*$ && "$pid" != "$$" ]] || continue
    token="$(verdict_audit_process_start_token "$pid" 2>/dev/null)" || continue
    kill -TERM "$pid" 2>/dev/null || continue
    deadline=$(( SECONDS + 10 ))
    while (( SECONDS < deadline )) && kill -0 "$pid" 2>/dev/null; do
      sleep 0.2
    done
    if [[ "$(verdict_audit_process_start_token "$pid" 2>/dev/null)" == "$token" ]]; then
      kill -KILL "$pid" 2>/dev/null || true
    fi
  done
}
