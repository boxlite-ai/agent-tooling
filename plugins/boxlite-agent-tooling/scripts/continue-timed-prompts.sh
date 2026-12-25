#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# Stop-hook continuation. Waits remain agent actions; deadlines are code.
set -euo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
for dependency in git jq perl date; do command -v "$dependency" >/dev/null || exit 2; done
# shellcheck source=../.agents/lib/verdict-audit-state.sh
source "$plugin/.agents/lib/verdict-audit-state.sh"
# shellcheck source=../.agents/lib/timed-user-prompt.sh
source "$plugin/.agents/lib/timed-user-prompt.sh"
# shellcheck source=../.agents/lib/user-question.sh
source "$plugin/.agents/lib/user-question.sh"
# shellcheck source=../.agents/lib/ordinary-question.sh
source "$plugin/.agents/lib/ordinary-question.sh"
payload="$(cat)"
repo="$(git -C "${CLAUDE_PROJECT_DIR:-$PWD}" rev-parse --show-toplevel 2>/dev/null)" || exit 0
names=(pr-review-request design-decision-request)
scope="$(verdict_audit_scope_from_hook_payload "$payload" "$repo" 2>/dev/null)" || scope=""
names+=("commit-audit-decision-request-$scope" "push-audit-decision-request-$scope")

# Ordinary questions bind to the session only; commits and branch switches keep them.
ordinary_continuation() {
  local path result reason items
  [[ -n "$scope" ]] || return 0
  local cwd
  cwd="$(jq -r '.cwd // empty' <<<"$payload")"
  path="$(ordinary_question_path "${cwd:-$repo}" "$scope")" || return 0
  [[ -e "$path" || -L "$path" ]] || return 0
  result="$(ordinary_question due "$path")" || exit 2
  if jq -e '.applied | length > 0' <<<"$result" >/dev/null; then
    items="$(jq -r '.applied[] | "- " + .question + " → " + .recommendation' <<<"$result")"
    reason="$(user_question render "$plugin" questions/ordinary-apply "items=$items")" || exit 2
  elif jq -e '.pending | length > 0' <<<"$result" >/dev/null; then
    reason="$(user_question render "$plugin" questions/ordinary-wait \
      "deadline=$(jq -r '[.pending[].deadline] | min' <<<"$result")")" || exit 2
  else
    return 0
  fi
  jq -nc --arg reason "$reason" '{decision:"block",reason:$reason}'
  exit 0
}

present=false
for name in "${names[@]}"; do
  [[ ! -e "$repo/.agents/state/$name.json" && ! -L "$repo/.agents/state/$name.json" ]] || present=true
done
[[ "$present" == true ]] || { ordinary_continuation; exit 0; }
session="$(jq -er '.session_id // "" | select(type=="string")' <<<"$payload")" || exit 2
head="$(git -C "$repo" rev-parse HEAD)" || exit 2
branch="$(git -C "$repo" branch --show-current)" || exit 2
for name in "${names[@]}"; do
  path="$repo/.agents/state/$name.json"
  [[ -e "$path" || -L "$path" ]] || continue
  request="$(timed_user_prompt_read "$path")" || exit 2
  request_session="$session"
  if [[ "$(jq -r .spec.fallback <<<"$request")" == reflect-again ]]; then
    # shellcheck source=../.agents/lib/git-audit-decision.sh
    source "$plugin/.agents/lib/git-audit-decision.sh"
    git_audit_decision_current "$request" || continue
    request_session="$scope"
  fi
  jq -e --arg repo "$repo" --arg head "$head" --arg branch "$branch" --arg session "$request_session" '
    . as $request | .spec.binding | (.root // .repo) == $repo and .head == $head
      and .branch == (if $request.spec.fallback == "reflect-again" and $branch == "" then "HEAD" else $branch end)
      and .session == $session' <<<"$request" >/dev/null || continue
  id="$(jq -er .id <<<"$request")" || exit 2
  request="$(timed_user_prompt status "$path" "$id")" || exit 2
  status="$(jq -r .status <<<"$request")"
  case "$status" in
    pending)
      reason="$(user_question instruction "$plugin" "$request")" || exit 2
      reason="$(user_question render "$plugin" questions/timed-continue-pending \
        "name=${name%-request}" "instruction=$reason")" || exit 2 ;;
    declined)
      [[ "$(jq -r .fallback_delivered <<<"$request")" == false ]] || continue
      reason="$(user_question render "$plugin" questions/pr-review-declined)" || exit 2
      timed_user_prompt fallback "$path" "$id" >/dev/null || exit 2 ;;
    expired)
      [[ "$(jq -r .fallback_delivered <<<"$request")" == false ]] || continue
      case "$(jq -r .spec.fallback <<<"$request")" in
        keep-blocked)
          reason="$(user_question render "$plugin" design/audit-expired)" || exit 2 ;;
        reflect-again) reason="$(user_question render "$plugin" questions/timed-continue-expired-git-audit)" || exit 2 ;;
        *) reason="$(user_question render "$plugin" questions/timed-continue-expired-review)" || exit 2 ;;
      esac
      timed_user_prompt fallback "$path" "$id" >/dev/null || exit 2 ;;
    *) continue ;;
  esac
  jq -nc --arg reason "$reason" '{decision:"block",reason:$reason}'
  exit 0
done
ordinary_continuation
