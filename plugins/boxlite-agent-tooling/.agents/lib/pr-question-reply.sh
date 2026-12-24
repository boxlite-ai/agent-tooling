#!/usr/bin/env bash
# Called after internal wakes have been filtered, or by the Claude question hook.
pr_question_reply() { # payload, checkout, plugin root
  local payload="$1" repo="$2" plugin="$3" reply path request id result answer tool declined
  [[ ! -L "$repo/.agents" && ! -L "$repo/.agents/state" ]] || return 1
  path="$repo/.agents/state/pr-review-request.json"
  # shellcheck source=timed-user-prompt.sh
  source "$plugin/.agents/lib/timed-user-prompt.sh" || return 1
  request="$(timed_user_prompt_read "$path")" || return 1
  jq -e --arg repo "$repo" --argjson event "$payload" \
    --arg branch "$(git -C "$repo" branch --show-current)" --arg head "$(git -C "$repo" rev-parse HEAD)" '
    .spec.prefix == "pr-review:" and (.spec.binding |
      .repo == $repo and (.session | strings | length > 0) and .session == $event.session_id
      and .branch == $branch and .head == $head)
  ' <<<"$request" >/dev/null || return 1
  id="$(jq -er .id <<<"$request")" || return 1
  reply="$(user_question review-event "$plugin" "$request" "$payload")" || return 1
  if tool="$(jq -er .present <<<"$reply")"; then
    timed_user_prompt review-present "$path" "$id" "$tool" >/dev/null
    return
  fi
  tool="$(jq -r '.tool // ""' <<<"$reply")" || return 1
  answer="$(jq -er .answer <<<"$reply")" || return 1
  # Render first: a missing prompt must not follow a recorded decision.
  declined="$(user_question render "$plugin" questions/pr-review-declined)" || return 1
  result="$(timed_user_prompt prompt-reply "$path" "$id" "$answer" "$tool")" || return 1
  if [[ "$(jq -r .status <<<"$result")" == declined ]]; then
    printf '%s\n' "$declined"
  else
    printf 'PR confirmation recorded. Retry the same guarded command.\n'
  fi
}
