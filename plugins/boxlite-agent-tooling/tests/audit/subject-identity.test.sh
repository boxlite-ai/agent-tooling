#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# Contract tests for subject-keyed commit/push audits (design #756): a prompt-epoch
# rotation must not orphan, split or void audit work whose Git binding is unchanged.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOOK="$REPO_ROOT/.agents/hooks/preflight-commit-push.sh"
CONTROL="$REPO_ROOT/.agents/hooks/auditor-control.sh"
PROMPT_HOOK="$REPO_ROOT/.agents/hooks/cancel-verdict-audit.sh"
FIXTURE="$REPO_ROOT/tests/audit/fixtures/audit-history-result.sh"
unset CODEX_SANDBOX CLAUDECODE AGENT_GATED GITHOOK_DELEGATED GITHOOK_KEEP_AUDIT

# shellcheck source=../lib/assert.sh
source "$REPO_ROOT/tests/lib/assert.sh"

R="$(mktemp -d)"
trap 'rm -rf "$R"' EXIT
git -C "$R" init -q
git -C "$R" config user.email t@t.test
git -C "$R" config user.name tester
printf '.agents/state/\n' > "$R/.gitignore"
printf 'x\n' > "$R/f"
git -C "$R" add -A
git -C "$R" commit -qm base
mkdir -p "$R/.agents/state"
COMMAND='git commit -m "fix: change"'

use_session() {  # session name
  SESSION="$1"
  SCOPE="git-$(printf '%s' "$SESSION" | git -C "$R" hash-object --stdin)"
  LINK="$R/.agents/state/auditor-control/audit-task.$SCOPE.commit-push-auditor.json"
  ACTIVE="$R/.agents/state/auditor-control/active.$SCOPE.commit-push-auditor.json"
  rm -f "$R/.agents/state/last-audit.json"
  prompt "start the change"
}

# A real UserPromptSubmit through the production hook rotates the prompt epoch.
prompt() {  # text
  jq -nc --arg session "$SESSION" --arg prompt "$1" \
    '{hook_event_name:"UserPromptSubmit",session_id:$session,prompt:$prompt}' \
    | (cd "$R" && CLAUDE_PROJECT_DIR="$R" BOXLITE_HOOK_HOST=claude bash "$PROMPT_HOOK") \
      >/dev/null 2>&1
}

epoch() { cat "$R/.agents/state/verdict-prompt-epoch.$SCOPE"; }

stage_change() {
  printf 'y%s\n' "$RANDOM" >> "$R/f"
  git -C "$R" add -A
}

decision() {  # -> deny, or allow when the hook exits 0 without a decision
  local out status
  out="$(jq -nc --arg command "$COMMAND" --arg session "$SESSION" \
    '{session_id:$session,hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$command}}' \
    | (cd "$R" && env -u PLUGIN_ROOT CLAUDE_PLUGIN_ROOT="$REPO_ROOT" CLAUDE_PROJECT_DIR="$R" \
        GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0='' bash "$HOOK"))"
  status=$?
  if [[ -z "$out" ]]; then
    [[ "$status" -eq 0 ]] && printf allow || printf 'error:%s' "$status"
  else
    jq -r '.hookSpecificOutput.permissionDecision // "allow"' <<<"$out"
  fi
}

start() {  # generation -> exit status of the native SubagentStart publication
  jq -nc --arg session "$SESSION" --arg generation "$1" \
    '{hook_event_name:"SubagentStart",session_id:$session,agent_id:$generation,
      agent_type:"boxlite-agent-tooling:commit-push-auditor"}' \
    | (cd "$R" && CLAUDE_PROJECT_DIR="$R" bash "$CONTROL" publish-start) >/dev/null 2>&1
}

stop() {  # generation
  jq -nc --arg session "$SESSION" --arg generation "$1" \
    '{hook_event_name:"SubagentStop",session_id:$session,agent_id:$generation,
      agent_type:"boxlite-agent-tooling:commit-push-auditor",stop_hook_active:true,
      last_assistant_message:"PASS"}' \
    | (cd "$R" && env -u PLUGIN_ROOT CLAUDE_PLUGIN_ROOT="$REPO_ROOT" CLAUDE_PROJECT_DIR="$R" \
        bash "$CONTROL") >/dev/null 2>&1
}

write_pass_dossier() {
  local input="$R/.agents/state/last-audit.json" history
  # shellcheck disable=SC2012  # fixture names are hex; newest is the prepared input
  history="$(ls -t "$R"/.agents/state/audit-input-*.json | head -1)"
  jq -nc '{verdict:"PASS",findings:[],advisories:[],commit_subject_hash:""}' > "$input"
  bash "$FIXTURE" "$(jq -nc --arg path "$history" '{history_path:$path}')" "$input" bind
}

attempts() {  # -> "id:verdict" per attempt across this session's commit histories
  local file
  for file in "$R"/.agents/state/audit-history-*.json; do
    [[ -e "$file" ]] || continue
    jq -r --arg scope "$SCOPE" 'select(.context.session == $scope and .context.gate == "commit")
      | .attempts[] | "\(.id):\(.outcome.verdict // "open")"' "$file"
  done | paste -sd' ' -
}

histories() {  # -> number of commit history files for this session
  local file count=0
  for file in "$R"/.agents/state/audit-history-*.json; do
    [[ -e "$file" ]] || continue
    jq -e --arg scope "$SCOPE" '.context.session == $scope and .context.gate == "commit"' \
      "$file" >/dev/null && count=$((count + 1))
  done
  printf '%s' "$count"
}

echo "A prompt between the deny and SubagentStart keeps the attempt claimable (#751)"
use_session subject-start
stage_change
check_eq "the change is denied for an audit" "$(decision)" deny
before="$(epoch)"
prompt "how is it going?"
check_eq "the prompt rotated the epoch" "$([[ "$(epoch)" != "$before" ]] && echo yes)" yes
start auditor-751; status=$?
check_eq "SubagentStart registers the auditor" "$status" 0
check_eq "the task link names the auditor" "$(jq -r .host_agent_id "$LINK")" auditor-751
check_eq "the active record names the auditor" \
  "$(jq -r .generation "$ACTIVE" 2>/dev/null)" auditor-751

echo "A second auditor cannot claim an attempt another auditor holds"
start auditor-other; status=$?
check_eq "the second start is refused" "$([[ "$status" -ne 0 ]] && echo refused)" refused
check_eq "the first auditor keeps the task link" "$(jq -r .host_agent_id "$LINK")" auditor-751

echo "A prompt keeps the open attempt in one history"
use_session subject-history
stage_change
decision >/dev/null
first="$(attempts)"
prompt "keep going"
decision >/dev/null
check_eq "the retry reuses the open attempt" "$(attempts)" "$first"
check_eq "one commit history exists" "$(histories)" 1

echo "A PASS for an unchanged binding survives a prompt (#720)"
use_session subject-pass
stage_change
decision >/dev/null
start auditor-pass
write_pass_dossier
stop auditor-pass
check_eq "the attempt recorded PASS" "$(attempts | sed 's/.*://')" PASS
prompt "status?"
check_eq "the same commit is allowed after the prompt" "$(decision)" allow

echo "A changed binding after a prompt still requires a new audit"
use_session subject-change
stage_change
decision >/dev/null
start auditor-change
write_pass_dossier
stop auditor-change
prompt "one more edit"
stage_change
check_eq "the changed commit is denied" "$(decision)" deny
check_eq "the new attempt opens in the same history" \
  "$(histories):$(attempts | sed 's/.*://')" "1:open"

assert_result
