#!/usr/bin/env bash
# Requires verdict-audit-state.sh. One batch per host session, valid for one prompt.
question_research_context() {  # checkout, host, hashed session -> set paths and epoch
  local root state
  [[ "$2" == claude || "$2" == codex ]] || return 1
  [[ "$3" =~ ^git-[0-9a-f]{40}([0-9a-f]{24})?$ ]] || return 1
  root="$(git -C "$1" rev-parse --show-toplevel)" || return 1
  state="$root/.agents/state"
  [[ -d "$state" && ! -L "$root/.agents" && ! -L "$state" ]] || return 1
  question_epoch_path="$(verdict_audit_state_path "$state/verdict-prompt-epoch" "$3")"
  question_epoch="$(verdict_audit_read_single_record "$question_epoch_path")" || return 1
  [[ "$question_epoch" =~ ^[1-9][0-9]*-[1-9][0-9]*-[0-9]+$ ]] || return 1
  # shellcheck disable=SC2034 # Shared with the recorder and hook.
  question_receipt="$(verdict_audit_state_path "$state/question-research-$2.json" "$3")"
}
