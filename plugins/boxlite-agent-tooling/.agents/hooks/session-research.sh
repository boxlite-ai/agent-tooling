#!/usr/bin/env bash
# Best-effort SessionStart context. Only the packaged prompt reaches the model.
set -uo pipefail

jq -es 'length == 1 and (.[0] | .hook_event_name == "SessionStart" and
  (.source == "startup" or .source == "new" or .source == "clear"))' \
  >/dev/null 2>&1 || exit 0

plugin_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)" || exit 0
# shellcheck source=../lib/subagent.sh
source "$plugin_root/.agents/lib/subagent.sh" || exit 0
reminder="$(subagent_prompt reminders/session-research "$plugin_root")" || exit 0

# Copilot CLI and the OMP bridge read additionalContext at the top level.
jq -cn --arg host "$(hook_host_kind)" --arg text "$reminder" '
  if $host == "unknown" then {additionalContext: $text}
  else {hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $text}}
  end' || exit 0
