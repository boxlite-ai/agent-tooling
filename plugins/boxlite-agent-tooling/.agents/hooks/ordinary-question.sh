#!/usr/bin/env bash
# End ordinary-question deadlines: a human prompt answers them; a launcher card answers or applies them.
# UserPromptSubmit and Claude PostToolUse(AskUserQuestion). Silent when no record exists.
set -uo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)" || exit 2
for lib in verdict-audit-state timed-user-prompt ordinary-question user-question; do
  # shellcheck source=/dev/null
  source "$plugin/.agents/lib/$lib.sh" || exit 2
done
payload="$(head -c 1048577)" || exit 2
(( ${#payload} <= 1048576 )) || exit 2
cwd="$(jq -er '.cwd // empty' <<<"$payload" 2>/dev/null)" || cwd="${CLAUDE_PROJECT_DIR:-$PWD}"
scope="$(verdict_audit_scope_from_hook_payload "$payload" "$cwd" 2>/dev/null)" || exit 0
path="$(ordinary_question_path "$cwd" "$scope")" || exit 0
[[ -e "$path" || -L "$path" ]] || exit 0

case "$(jq -r .hook_event_name <<<"$payload")" in
  UserPromptSubmit)
    # Host frames and the PR-watch heartbeat are not human replies. A Codex question reply is.
    jq -e '(.prompt | strings | gsub("\\A\\s+|\\s+\\z"; "")) as $text |
      (([$text | match("<(task-notification|agent-message|cross-session-message)[\\s>]"; "g")] | length) == 1
        and ($text | test("\\A<(task-notification|agent-message|cross-session-message)[\\s>][\\s\\S]*</(task-notification|agent-message|cross-session-message)>(\\s*<system-reminder>[\\s\\S]*</system-reminder>)?\\z")))
      or ($text | split("\n")[0] | rtrimstr("\r") == "boxlite-scheduled: pr-watch")' \
      <<<"$payload" >/dev/null && exit 0
    ordinary_question answer "$path" >/dev/null || exit 2 ;;
  PostToolUse)
    [[ "$(jq -r .tool_name <<<"$payload")" == AskUserQuestion ]] || exit 0
    # Match card lines to entries by their Question field; only an unanswered timeout applies.
    outcome="$(jq -ce '
      def ask: split(" | Question — ") | if length > 1 then .[-1] else empty end;
      .tool_response as $response |
      [.tool_input.questions[]? | .question | strings | . as $line | ask as $ask |
        {ask:$ask, answered:(($response.answers[$line] // "" | tostring | length > 0)
          and ($response.annotations[$line].unanswered != true))}] as $items |
      ($response.afkTimeoutMs != null) as $timeout |
      {answered:[$items[] | select(.answered or ($timeout | not)) | .ask],
       timed_out:[$items[] | select((.answered | not) and $timeout) | .ask]}' <<<"$payload")" || exit 0
    result="$(ordinary_question card "$path" "$outcome")" || exit 2
    jq -e '.applied | length > 0' <<<"$result" >/dev/null || exit 0
    items="$(jq -r '.applied[] | "- " + .question + " → " + .recommendation' <<<"$result")"
    context="$(user_question render "$plugin" questions/ordinary-apply "items=$items")" || exit 2
    jq -nc --arg context "$context" \
      '{hookSpecificOutput:{hookEventName:"PostToolUse",additionalContext:$context}}' ;;
esac
exit 0
