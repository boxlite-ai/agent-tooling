#!/usr/bin/env bash
# Source-only PR size facade. Requires pr-target, jq, user-question, and verdict-audit-state.

_pr_size_snapshot() { # resolved target -> target identity plus code additions
  local target="$1" repository host head base response filter
  repository="$(jq -r .repo <<<"$target")"; host="$(jq -r .host <<<"$target")"
  head="$(jq -r .head <<<"$target")"; base="$(jq -r .base <<<"$target")"
  # All publication paths use one file-level comparison and the same classifier.
  # GitHub returns at most 300 files; the filter rejects possibly truncated input.
  response="$(_pr_target_gh api --hostname "$host" "repos/$repository/compare/$base...$head")" || return 2
  filter="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/pr-size.jq" || return 2
  response="$(jq -ce --arg head "$head" --arg base "$base" -f "$filter" <<<"$response")" || return 2
  jq -cS --argjson target "$(pr_target_binding "$target")" '$target + .' <<<"$response"
}

pr_size_check() { # context JSON {project,tooling}, resolved target
  local context="$1" target="$2" snapshot shown state lines ask message project tooling
  project="$(jq -er .project <<<"$context")" || return 2
  tooling="$(jq -er .tooling <<<"$context")" || return 2
  [[ "$(jq -r .undo <<<"$target")" != true ]] || return 0
  if ! snapshot="$(_pr_size_snapshot "$target")"; then
    printf 'Cannot determine the exact PR size. Use a direct command in its checkout, push the current branch first, and resolve API or target errors before retrying.\n'
    return 1
  fi
  lines="$(jq -r .lines <<<"$snapshot")"
  (( lines > 400 )) || return 0
  # Commits and the PR number stay out: base movement or creation keeps the agent's choice.
  shown="$(jq -cS '{host,repo,base_ref,head_ref,lines}' <<<"$snapshot")" || return 2
  mkdir -p "$project/.agents/state" || return 2
  state="$project/.agents/state/pr-size-shown.json"
  # An unreadable record counts as not shown.
  [[ "$(verdict_audit_read_single_record "$state" 2>/dev/null)" != "$shown" ]] || return 0
  ask="$(user_question pr-size "$tooling")" || return 2
  message="$(user_question render "$tooling" pr/pr-size-choice "lines=$lines" "ask=$ask")" || return 2
  # Record only after rendering, so a retry never passes on rules the agent did not get.
  printf '%s\n' "$shown" | verdict_audit_write_atomic "$state" || {
    printf 'Cannot record the PR size at %s; resolve it before retrying.\n' "$state"
    return 1
  }
  printf '%s\n' "$message"
  return 1
}
