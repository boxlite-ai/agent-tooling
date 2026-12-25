#!/usr/bin/env bash
# Route Claude's native review question to the shared PR reply validator.
# Ordinary launcher cards end their deadline first; they are never review cards.
# shellcheck source-path=SCRIPTDIR
set -uo pipefail

deny() { printf 'PR review question: %s\n' "$1" >&2; exit 2; }
raw_payload="$(cat)"
if ordinary="$(bash "$(dirname "${BASH_SOURCE[0]}")/ordinary-question.sh" <<<"$raw_payload")" &&
   [[ -n "$ordinary" ]]; then
  printf '%s\n' "$ordinary"
  exit 0
fi
payload="$(jq -ces '
  select(length == 1) | .[0] | objects |
  if any(.tool_input.questions[]? | objects | select(.header == "PR review") | .question | strings;
         test("\\[[0-9a-fA-F]{12}\\]\\?\\z")) then
    select(.tool_name == "AskUserQuestion" and (.hook_event_name | IN("PreToolUse", "PostToolUse")))
  else {} end
' <<<"$raw_payload")" || deny 'Expected one valid AskUserQuestion event.'
[[ "$payload" != '{}' ]] || exit 0

for dependency in git perl date; do
  command -v "$dependency" >/dev/null || deny "Missing $dependency."
done
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)" || exit 2
# shellcheck source=../lib/hook-host.sh
source "$plugin/.agents/lib/hook-host.sh" || exit 2
[[ "$(hook_host_kind)" == claude ]] || deny 'Expected a Claude hook.'
repo="$(git -C "${CLAUDE_PROJECT_DIR:-$PWD}" rev-parse --show-toplevel)" || exit 2
repo="$(cd "$repo" && pwd -P)" || exit 2
# shellcheck source=../lib/verdict-audit-state.sh
source "$plugin/.agents/lib/verdict-audit-state.sh" || exit 2
# shellcheck source=../lib/pr-question-reply.sh
source "$plugin/.agents/lib/pr-question-reply.sh" || exit 2
# shellcheck source=../lib/user-question.sh
source "$plugin/.agents/lib/user-question.sh" || exit 2
pr_question_reply "$payload" "$repo" "$plugin" || deny 'Check the pending request, session and deadline.'
