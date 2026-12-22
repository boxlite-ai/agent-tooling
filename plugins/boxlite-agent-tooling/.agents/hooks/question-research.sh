#!/usr/bin/env bash
# Check native questions, Claude display batches, or the last reply at Stop.
set -uo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)" || exit 2
# shellcheck source=../lib/user-question.sh
source "$plugin/.agents/lib/user-question.sh" || exit 2
# shellcheck source=../lib/verdict-audit-state.sh
source "$plugin/.agents/lib/verdict-audit-state.sh" || exit 2
# shellcheck source=../lib/question-research.sh
source "$plugin/.agents/lib/question-research.sh" || exit 2
# shellcheck source=../lib/hook-host.sh
source "$plugin/.agents/lib/hook-host.sh" || exit 2
host="$(hook_host_kind)"
[[ "$host" == claude || "$host" == codex ]] || exit 0
payload="$(head -c 1048577)" || exit 2
(( ${#payload} <= 1048576 )) || exit 2
event="$(jq -er .hook_event_name <<<"$payload")" || exit 2
case "$event" in
  MessageDisplay|Stop)
    jq -e '(.delta // .last_assistant_message // "") | test("[?？]")' <<<"$payload" >/dev/null || exit 0 ;;
  PreToolUse)
    case "$(jq -r .tool_name <<<"$payload")" in
      AskUserQuestion|request_user_input|request_user_input_async) ;;
      *) exit 0 ;;
    esac
    # Only the exact fixed escalation has a separate auditor-owned lifecycle.
    if [[ "$host" == claude ]] && jq -e '.tool_name=="AskUserQuestion" and
        .tool_input.questions[0].header=="Auditor"' <<<"$payload" >/dev/null; then
      for auditor in commit-push-auditor verdict-auditor; do
        spec="$(user_question render "$plugin" audit/auditor-question "auditor=$auditor" \
          keep_command_json=null override_command_json=null)" || exit 2
        jq -e --argjson card "$spec" '.tool_input.questions == [($card |
          del(.options[].command, .options[].commandLabel))]' <<<"$payload" >/dev/null && exit 0
      done
    fi ;;
  *) exit 0 ;;
esac

cwd="$(jq -er '.cwd // empty' <<<"$payload")" || cwd="$PWD"
scope_args=""
receipt='{}'
if scope="$(verdict_audit_scope_from_hook_payload "$payload" "$cwd" 2>/dev/null)" &&
   question_research_context "$cwd" "$host" "$scope"; then
  scope_args=" --scope $host $scope"
  receipt="$(verdict_audit_read_single_record "$question_receipt" 2>/dev/null)" || receipt='{}'
fi
if QUESTION_RECEIPT="$receipt" python3 -IB "$plugin/scripts/question-research.py" check "${question_epoch:-}" <<<"$payload"; then
  # Bind a single-use Claude review only after the whole batch passes.
  if [[ "$host" == claude && "$event" == PreToolUse ]]; then
    exec bash "$plugin/.agents/hooks/pr-review-question.sh" <<<"$payload"
  fi
  exit 0
fi
user_question research "$plugin" "$scope_args" >&2
exit 2
