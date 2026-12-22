#!/usr/bin/env bash
# Called after internal wakes have been filtered, or by the Claude question hook.
pr_question_reply() { # payload, checkout, plugin root
  local payload="$1" repo="$2" plugin="$3" reply prefix path request id result answer tool=""
  [[ ! -L "$repo/.agents" && ! -L "$repo/.agents/state" ]] || return 1
  if jq -e '.hook_event_name=="UserPromptSubmit" and (.prompt | strings | test("^\\s*pr-size-exception:"))' \
      <<<"$payload" >/dev/null; then
    prefix=pr-size-exception:
    path="$repo/.agents/state/pr-size-request.json"
    reply="$(user_question reply "$plugin" "$payload")" || return 1
    id="$(jq -er 'select(.prefix=="pr-size-exception:") | .id' <<<"$reply")" || return 1
    answer="$(jq -er .text <<<"$reply")" || return 1
  else
    prefix=pr-review:
    path="$repo/.agents/state/pr-review-request.json"
  fi
  # shellcheck source=timed-user-prompt.sh
  source "$plugin/.agents/lib/timed-user-prompt.sh" || return 1
  request="$(timed_user_prompt_read "$path")" || return 1
  jq -e --arg prefix "$prefix" --arg repo "$repo" --argjson event "$payload" \
    --arg branch "$(git -C "$repo" branch --show-current)" --arg head "$(git -C "$repo" rev-parse HEAD)" '
    .spec.prefix == $prefix and (.spec.binding |
      (.root // .repo) == $repo and (.session | strings | length > 0) and .session == $event.session_id
      and .branch == $branch and .head == $head)
  ' <<<"$request" >/dev/null || return 1
  if [[ "$prefix" == pr-review: ]]; then
    id="$(jq -er .id <<<"$request")" || return 1
    reply="$(user_question review-event "$plugin" "$request" "$payload")" || return 1
    if tool="$(jq -er .present <<<"$reply")"; then
      timed_user_prompt review-present "$path" "$id" "$tool" >/dev/null
      return
    fi
    tool="$(jq -r '.tool // ""' <<<"$reply")" || return 1
    answer="$(jq -er .answer <<<"$reply")" || return 1
  fi
  result="$(timed_user_prompt prompt-reply "$path" "$id" "$answer" "$tool")" || return 1
  if [[ "$(jq -r .status <<<"$result")" != declined ]]; then
    printf 'PR confirmation recorded. Retry the same guarded command.\n'
  elif [[ "$prefix" == pr-review: ]]; then
    printf 'Review declined. Leave the PR in draft or uncreated.\n'
  else
    printf 'PR size choice recorded. Follow the split fallback.\n'
  fi
}
