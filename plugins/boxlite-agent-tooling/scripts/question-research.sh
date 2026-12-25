#!/usr/bin/env bash
# Fetch public references explicitly. Only the URL reaches the transport.
set -uo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)" || exit 2
# shellcheck source=../.agents/lib/verdict-audit-state.sh
source "$plugin/.agents/lib/verdict-audit-state.sh" || exit 2
# shellcheck source=../.agents/lib/question-research.sh
source "$plugin/.agents/lib/question-research.sh" || exit 2

fail() { printf 'question-research: %s\n' "$1" >&2; exit 2; }
if [[ "${1:-}" == --scope && $# -ge 3 ]]; then
  host="$2"; scope="$3"; shift 3
else
  case "${CODEX_THREAD_ID:+codex}:${CLAUDE_CODE_SESSION_ID:+claude}" in
    codex:) host=codex; session="$CODEX_THREAD_ID" ;;
    :claude) host=claude; session="$CLAUDE_CODE_SESSION_ID" ;;
    *) fail 'use one active host session or the --scope supplied by the question hook' ;;
  esac
  scope="$(verdict_audit_scope_identity "$session" "$PWD")" || fail 'session unavailable'
fi
question_research_context "$PWD" "$host" "$scope" || fail 'current prompt unavailable, check UserPromptSubmit and the checkout'
batch="$(python3 -IB "$plugin/scripts/question-research.py" read "$@")" || exit 2
printf '%s\n' "$batch" | jq -c '.[] | {url,untrusted_source:.body}' || fail 'cannot print sources'
[[ "$(verdict_audit_read_single_record "$question_epoch_path")" == "$question_epoch" ]] || fail 'prompt changed during research'
receipt="$(printf '%s' "$batch" | jq -ce --arg epoch "$question_epoch" \
  '{epoch:$epoch,reads:map(.proof),ordinary:map(select(.ordinary).proof)}')" || fail 'cannot prepare receipt'
printf '%s\n' "$receipt" | verdict_audit_write_atomic "$question_receipt" || fail 'cannot record research'
