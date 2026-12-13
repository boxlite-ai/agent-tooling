#!/usr/bin/env bash
# Records the human's typed design decision. Always exits 0.
# shellcheck source-path=SCRIPTDIR
set -uo pipefail
say() { printf 'design-decision: %s\n' "$1"; exit 0; }
for dependency in jq git perl date; do command -v "$dependency" >/dev/null 2>&1 || say "missing $dependency; nothing recorded"; done
payload="$(head -c 1048577)"
(( ${#payload} <= 1048576 )) || say 'prompt exceeds inspection limit; nothing recorded'
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../lib/user-question.sh
source "$plugin/.agents/lib/user-question.sh" || say 'question library unavailable; nothing recorded'
reply="$(user_question reply "$plugin" "$payload" 2>/dev/null)" || say 'use a typed decision with its request ID; nothing recorded'
prefix="$(jq -r .prefix <<<"$reply")"
[[ "$prefix" == design-decision: || "$prefix" == design-disclosure: ]] || exit 0
id="$(jq -er .id <<<"$reply")" || say 'request ID unavailable; nothing recorded'
line="$(jq -er .text <<<"$reply")" || say 'unreadable prompt; nothing recorded'
repo="$(git -C "${CLAUDE_PROJECT_DIR:-$PWD}" rev-parse --show-toplevel 2>/dev/null)" || say 'no repository; nothing recorded'
# shellcheck source=../lib/verdict-audit-state.sh
source "$plugin/.agents/lib/verdict-audit-state.sh" || say 'state library unavailable; nothing recorded'
# shellcheck source=../lib/timed-user-prompt.sh
source "$plugin/.agents/lib/timed-user-prompt.sh" || say 'decision library unavailable; nothing recorded'
# Publication and human acceptance share one clone-wide transition owner.
for library in reply-summary concise-writing design-doc; do
  # shellcheck source=/dev/null
  source "$plugin/.agents/lib/$library.sh" || say 'design transition unavailable; nothing recorded'
done
if [[ "$prefix" == design-disclosure: ]]; then
  # shellcheck source=../lib/hook-host.sh
  source "$plugin/.agents/lib/hook-host.sh" || say 'host unavailable; nothing recorded'
  jq -e '.hook_event_name == "UserPromptSubmit"' <<<"$payload" >/dev/null || exit 0
  scope="$(verdict_audit_scope_from_hook_payload "$payload" "$repo")" || say 'no disclosure session; nothing recorded'
  jq -nc --arg session "$scope" --arg host "$(hook_host_kind)" --arg id "$id" --arg line "$line" \
    '{session:$session,host:$host,id:$id,line:$line}' |
    design_doc_transaction "$repo" disclosure-reply "$repo" >/dev/null 2>&1 || say 'disclosure reply did not match a pending request'
  say 'disclosure decision recorded'
fi
state="$repo/.agents/state/design-decision-request.json"
[[ -e "$state" || -L "$state" ]] || say 'no research decision is pending; nothing recorded'
answer="$(jq -nc --argjson payload "$payload" --arg id "$id" --arg line "$line" \
  '{payload:$payload,id:$id,line:$line}' | design_doc_transaction "$repo" human-reply "$repo" 2>&1)" \
  || say "${answer:-the pending design changed}; nothing recorded"
say "$answer"
