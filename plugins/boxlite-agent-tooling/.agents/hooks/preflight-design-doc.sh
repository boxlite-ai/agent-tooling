#!/usr/bin/env bash
# Library subprocesses use their own request local; this hook captures the returned request.
# shellcheck disable=SC2031
# PreToolUse: before repository edits, require the current design, an independent
# audit verdict for its exact content, and advice on that verdict. Active auditors
# may write their assigned reports.
# Native tool names/denials: openai/codex codex-rs/hooks/src/events/pre_tool_use.rs:30-44.
set -uo pipefail
plugin_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
owner=''
deny() {
  [[ -z "$owner" ]] || printf 'design-doc: continue in target worktree %q\n' "$owner" >&2
  printf 'design-doc: %s\n' "$1" >&2
  exit 2
}
for dependency in jq perl git curl python3; do
  command -v "$dependency" >/dev/null 2>&1 || deny "required command missing: $dependency"
done
payload="$(head -c 1048577)"
(( ${#payload} <= 1048576 )) || deny 'tool input exceeds the inspection limit'
tool="$(jq -er '.tool_name | strings | select(length > 0)' <<<"$payload")" || deny 'invalid tool input'
case "$tool" in
  Write|Edit|MultiEdit|NotebookEdit|apply_patch) ;;
  *) deny 'unrecognized tool at the code-edit boundary' ;;
esac
# shellcheck source=../lib/hook-host.sh
source "$plugin_root/.agents/lib/hook-host.sh" || deny 'hook payload library unavailable'
cwd="$(hook_payload_workdir "$payload" "${CLAUDE_PROJECT_DIR:-$PWD}")" \
  || deny 'invalid working directory'
[[ -d "$cwd" ]] || deny 'working directory is unavailable'

# shellcheck source=../lib/git-environment.sh
source "$plugin_root/.agents/lib/git-environment.sh" || deny 'Git environment helper unavailable'
tooling_git_clear_repository_environment || deny 'cannot isolate Git worktree discovery'
# Editor paths or apply_patch file headers (openai/codex codex-rs/apply-patch/src/parser.rs:39-42);
# Codex passes the patch as tool_input.command (codex-rs/core/src/hook_runtime.rs:233-234).
# Keep even empty headers until validation so no target can drop out of a patch.
targets="$(jq -er --arg tool "$tool" '
  (if $tool == "apply_patch" then
     [.tool_input.command | strings | splits("\n")
      | capture("^\\s*\\*\\*\\* (?:(?:Add|Delete|Update) File|Move to):(?<path>.*)").path
      | if startswith(" ") then .[1:] | sub("\\s+\\z"; "") else "" end]
   elif $tool == "NotebookEdit" then [.tool_input.notebook_path]
   else [.tool_input.file_path] end)
  | select(length > 0 and all(.[]; type == "string" and test("\\A[^\r\n\u0000]+\\z"))) | .[]' \
  <<<"$payload")" || deny 'missing or invalid edit targets'
owners="$(python3 -I -X utf8 "$plugin_root/.agents/lib/edit_scope.py" "$cwd" <<<"$targets")" \
  || deny 'cannot determine target worktrees'
# No managed targets. Leave unrelated projects untouched, including their state directories.
[[ -n "$owners" ]] || exit 0

# shellcheck source=../lib/tooling-profile.sh
source "$plugin_root/.agents/lib/tooling-profile.sh" || deny 'installation checks unavailable'
# shellcheck source=../lib/verdict-audit-state.sh
source "$plugin_root/.agents/lib/verdict-audit-state.sh" || deny 'state library unavailable'
# shellcheck source=../lib/audit-report-scope.sh
source "$plugin_root/.agents/lib/audit-report-scope.sh" || deny 'audit report scope unavailable'
if audit_report_write_allowed "$payload" "$cwd" "$targets" >/dev/null 2>&1; then
  exit 0
fi
# shellcheck source=../lib/reply-summary.sh
source "$plugin_root/.agents/lib/reply-summary.sh" || deny 'writing checks unavailable'
# shellcheck source=../lib/concise-writing.sh
source "$plugin_root/.agents/lib/concise-writing.sh" || deny 'summary check unavailable'
# shellcheck source=../lib/design-doc.sh
source "$plugin_root/.agents/lib/design-doc.sh" || deny 'document verifier unavailable'
# shellcheck source=../lib/subagent.sh
source "$plugin_root/.agents/lib/subagent.sh" || deny 'prompt loader unavailable'
# shellcheck source=../lib/user-question.sh
source "$plugin_root/.agents/lib/user-question.sh" || deny 'question library unavailable'
# A block the agent can resolve alone is recorded for its session, so the Stop gate
# can continue the turn once (scripts/continue-workflow.sh). Human-choice denials
# record nothing. A failed write never changes the denial.
record_agent_block() {  # reason
  local root="$owner" branch scope
  branch="$(git -C "$root" symbolic-ref --quiet --short HEAD 2>/dev/null)" || return 0
  scope="$(verdict_audit_scope_from_hook_payload "$payload" "$root" 2>/dev/null)" || return 0
  mkdir -p "$root/.agents/state" 2>/dev/null || return 0
  jq -nc --arg branch "$branch" --arg reason "$1" '{branch:$branch,reason:$reason}' \
    | verdict_audit_write_atomic "$root/.agents/state/design-gate-block-$scope.json" 2>/dev/null || :
}
listed() { jq -r --arg key "$1" '.[$key][] | "- " + .' <<<"$request"; }
session="$(jq -r '.session_id // "" | strings' <<<"$payload")" || session=''

# A stopped loop waits for a human choice. Apply the recorded choice once.
design_decision() {
  local root decisions spec decision choice reason reply_format id previous='' recovered
  # shellcheck source=../lib/timed-user-prompt.sh
  source "$plugin_root/.agents/lib/timed-user-prompt.sh" || deny 'design decision unavailable'
  root="$(jq -r .repo_root <<<"$request")"
  mkdir -p "$root/.agents/state" || deny 'design decision state unavailable'
  decisions="$root/.agents/state/design-decision-request.json"
  if ! spec="$(jq -c --arg session "$session" --arg head "$(git -C "$root" rev-parse HEAD 2>/dev/null)" \
      --arg branch "$(git -C "$root" branch --show-current 2>/dev/null)" \
      '{binding:{root:.repo_root, branch:$branch, head:$head, session:$session, url:.design_url,
        content_sha256, history_hash, fails, stop},
        prefix:"design-decision:", fallback:"keep-blocked"}' <<<"$request")"; then
    deny 'design decision unavailable'
  fi
  if [[ -f "$decisions" && -n "$session" && "$session" == "${CODEX_THREAD_ID:-}" &&
        "$(hook_host_kind)" == codex && -z "${CLAUDE_CODE_SESSION_ID:-}" ]]; then
    previous="$(timed_user_prompt_read "$decisions" | jq -er .id)" || previous=''
  fi
  decision="$(timed_user_prompt request "$decisions" "$spec" 2>&1)" || deny "$decision"
  # Only retry a previously issued request. The transaction reads its own evidence.
  if [[ -n "$previous" ]] && jq -e --arg id "$previous" \
      '.id==$id and (.status=="pending" or .status=="expired")' <<<"$decision" >/dev/null &&
      recovered="$(design_doc_transaction "$root" desktop-redesign "$root" "$previous" </dev/null)"; then
    decision="$recovered"
  fi
  case "$(jq -r .status <<<"$decision")" in
    accepted)
      if ! choice="$(user_question design-choice "$plugin_root" "$decision")" \
         || ! design_doc_binding decide "$owner" "$choice" >/dev/null \
         || ! timed_user_prompt consume "$decisions" "$(jq -r .id <<<"$decision")" >/dev/null; then
        deny 'the design decision could not be applied'
      fi
      status=0
      request="$(design_doc_binding edit "$owner")" || status=$?
      (( status != 0 )) || return 0
      (( status == 3 )) || deny 'audit request unreadable' ;;
    expired)
      decision="$(user_question render "$plugin_root" design/audit-expired)" \
        || deny 'redesign instruction unavailable'
      deny "$decision"$'\n\nOpen findings:\n'"$(listed open_findings)" ;;
    *)
      reason='the FAIL limit was reached'
      [[ "$(jq -r .stop <<<"$request")" == cap ]] || reason='the number of blocking findings did not drop'
      id="$(jq -er .id <<<"$decision")" || deny 'request id unavailable'
      if ! decision="$(user_question instruction "$plugin_root" "$decision")" \
         || ! reply_format="$(user_question design-format "$plugin_root" "$id")" \
         || ! decision="$(user_question render "$plugin_root" design/audit-stopped "reason=$reason" \
           "fails=$(jq -r .fails <<<"$request")" "findings=$(listed open_findings)" \
           "instruction=$decision" "reply_format=$reply_format")"; then
        deny 'audit instruction unavailable'
      fi
      deny "$decision" ;;
  esac
}

# A successful approval or overrule only clears this owner. Keep the report
# exception above scoped to the invoking task and the complete target list.
while IFS= read -r record <&3; do
  # A fixed revision prefix keeps spaces and tabs in the worktree path intact.
  revision="${record%% *}"
  owner="${record#* }"
  profile="$owner/.agent-tooling/profile.json"
  if [[ -e "$profile" ]]; then
    tooling_profile_read "$profile" || deny "repair agent-tooling: $tooling_profile_error"
  fi
  tooling_hold_read "$owner/.agent-tooling/hold" || deny "repair agent-tooling: $tooling_profile_error"
  [[ -z "$hold_sha" || "$hold_sha" == "$revision" ]] || deny 'repair agent-tooling: hold revision is not installed'
  status=0
  request="$(design_doc_binding edit "$owner")" || status=$?
  (( status != 0 )) || continue
  if (( status != 3 )); then
    instruction="$(subagent_prompt design/design-required "$plugin_root" "plugin_root=$plugin_root")" \
      || deny 'design instruction unavailable'
    record_agent_block design-required
    deny "$instruction"
  fi
  # The design is bound and readable, but no audit PASS matches its content yet.
  jq -e 'type == "object"' <<<"$request" >/dev/null 2>&1 || deny 'audit request unreadable'
  [[ "$(jq -r '.running // false' <<<"$request")" != true ]] || deny 'The assigned design worker is running; wait for the current Bash action.'
  if [[ "$(jq -r .blocked <<<"$request")" == true ]]; then
    design_decision
    (( status != 0 )) || continue
  fi
  if [[ "$(jq -r '.shrink_pending // false' <<<"$request")" == true ]]; then
    message="$(user_question render "$plugin_root" design/audit-shrink)" || deny 'shrink instruction unavailable'
    deny "$message"
  fi
  if [[ "$(jq -r .redesign <<<"$request")" == true ]]; then
    message="$(user_question render "$plugin_root" design/audit-redesign \
      "design_url=$(jq -r .design_url <<<"$request")")" || deny 'redesign instruction unavailable'
    record_agent_block redesign-due
    deny "$message"
  fi
  if [[ "$(jq -r .reflection_due <<<"$request")" == true ]]; then
    message="$(subagent_prompt design/audit-reflect "$plugin_root" "plugin_root=$plugin_root" \
      "design_url=$(jq -r .design_url <<<"$request")" \
      "history_hash=$(jq -r .history_hash <<<"$request")" "failure_ids=$(jq -c .failure_ids <<<"$request")" \
      "findings=$(listed open_findings)")" || deny 'audit instruction unavailable'
    record_agent_block reflection-due
    deny "$message"
  fi
  # Result publication belongs to the fixed host-owned action, not native subagents.
  instruction="$(subagent_prompt design/worker-required "$plugin_root" "plugin_root=$plugin_root")" \
    || deny 'design worker instruction unavailable'
  if [[ "$(jq -r .advice_due <<<"$request")" == true ]]; then
    message="$(user_question render "$plugin_root" design/advice-required \
      "verdict=$(jq -r .verdict <<<"$request")" "advisories=$(listed advisories)" "instruction=$instruction")" \
      || deny 'advice instruction unavailable'
    block_reason='advice-due'
  elif [[ -n "$(listed findings)" ]]; then
    message="$(subagent_prompt design/audit-failed "$plugin_root" "findings=$(listed findings)" \
      "advice=$(listed advice)" "instruction=$instruction")" || deny 'audit instruction unavailable'
    block_reason='audit-failed'
  else
    message="$(subagent_prompt design/audit-required "$plugin_root" "instruction=$instruction")" \
      || deny 'audit instruction unavailable'
    block_reason='audit-required'
  fi
  record_agent_block "$block_reason"
  deny "$message"
done 3<<<"$owners"
