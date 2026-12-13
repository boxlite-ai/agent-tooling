#!/usr/bin/env bash
# PreToolUse hook: gate `git commit` / `git push` on a fresh audit verdict.
#
# The verdict comes from the commit-push-auditor spec
# (.claude/agents/commit-push-auditor.md), spawned by whichever built-in the running
# agent has. This gate never produces it.
#
# Flow on a denied attempt:
#   1. Hook denies the git tool call.
#   2. Reason text names the calling host's route to an auditor, or every route when
#      that host cannot be identified.
#   3. That auditor writes .agents/state/last-audit.json.
#   4. Parent retries -> hook reads the artifact and allows on PASS.
#
# Design notes
# ------------
# * Matcher scope: host PreToolUse matchers filter on the tool name only, so this
#   hook runs for every Bash call and exits 0 at once unless the command is a
#   candidate for `git commit` / `git push`.
#
# * One-shot consumption: a PASS is unlinked on the allow path, so every later
#   commit or push re-audits, even at the same HEAD. Re-staged content can never
#   ride on an earlier audit; commit-then-push of one HEAD audits twice.
#
# Tests: bash tests/audit/preflight-commit-push.test.sh
set -euo pipefail

infrastructure_failure() { # prerequisite, recovery; retain the existing fatal exit contract
  printf 'Next action: recover\nOwner: parent agent\nReason: %s\nNext step: %s\nResume when: the named prerequisite validates; retry the original Git operation.\n' "$1" "$2" >&2
  exit 2
}

command -v jq >/dev/null 2>&1 || infrastructure_failure 'Required command jq is unavailable' 'Restore jq on the host hook PATH and verify jq --version.'
payload="$(cat)" || infrastructure_failure 'Cannot read the host hook payload' 'Restore readable stdin and resubmit the same host tool call.'
command="$(printf '%s' "$payload" | jq -r '.tool_input.command // .tool_input.cmd // ""')" \
  || infrastructure_failure 'The host hook payload is not valid JSON' 'Resubmit the original tool call through the supported host JSON adapter.'

[[ "$command" == *git* && ( "$command" == *commit* || "$command" == *push* ) ]] || exit 0
tooling_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
lib_dir="$tooling_root/.agents/lib"

# Exit 2 blocks the tool call. A hook that merely crashes can be stepped over.
library_failure() { # library path
  infrastructure_failure "$1 could not load" 'Restore this library from the installed plugin version, reload the host, and run its Bash syntax check.'
}

# Gather argv without redirections. Only scanner-marked operators count,
# so a quoted '>' in an argument cannot turn that argument into a Git verb.
git_command_words() {
  local i word offset operator
  for ((i = 0; i < ${#shell_words[@]}; i++)); do
    word="${shell_words[i]}"
    if (( shell_word_redirections[i] )); then
      offset="${shell_word_redirect_offsets[i]}"
      operator="${word:offset}"
      word="${word:0:offset}"
      case "$operator" in
        '<'|'>'|'>>'|'<<'|'<<-'|'<<<'|'<>'|'>|'|'<&'|'>&'|'&>'|'&>>') i=$((i + 1)) ;;
      esac
      [[ -n "$word" && ! "$word" =~ ^[0-9]+$ ]] || continue
    fi
    argv+=("$word")
  done
}

# A prefix can remove the host's last marker between this hook and Git.
# Treat unset and ignore-environment options as requiring live ownership.
inspect_git_words() {
  local -a argv=()
  local index=0 count token marker_change="" in_env=0
  # An executable heredoc inherits the launching shell's environment.
  # Its outer prefix is outside this recursively scanned command.
  if (( recursive_scan_depth > 0 )); then marker_change=:origin; fi
  git_command_words
  count="${#argv[@]}"
  while (( index < count )); do
    token="${argv[index]}"
    if [[ "$token" =~ ^[A-Za-z_][A-Za-z0-9_]*\+?= ]] \
        || { (( in_env )) && [[ "$token" == *=* ]]; }; then
      case "${token%%[+=]*}" in
        CLAUDECODE|CODEX_SANDBOX|AGENT_GATED) marker_change=:origin ;;
      esac
      index=$((index + 1))
      continue
    fi
    case "${token##*/}" in
      env)
        in_env=1
        index=$((index + 1))
        while (( index < count )); do
          token="${argv[index]}"
          case "$token" in
            --) index=$((index + 1)); break ;;
            -|--ignore-environment|--unset=*) marker_change=:origin ;;
            --unset) marker_change=:origin; index=$((index + 1)) ;;
            --debug) ;;
            -*)
              # Short options cluster. Both -u and BSD -P take the rest
              # of their word or consume the following operand.
              [[ "$token" =~ ^-([iv]*)([uP].*)?$ ]] || break
              if [[ "${BASH_REMATCH[1]}" == *i* || "${BASH_REMATCH[2]:-}" == u* ]]; then
                marker_change=:origin
              fi
              if [[ "${BASH_REMATCH[2]:-}" == [uP] ]]; then index=$((index + 1)); fi ;;
            *) break ;;
          esac
          index=$((index + 1))
        done ;;
      git)
        (( index + 1 < count )) || return 0
        case "${argv[index+1]}" in
          commit|push) printf '%s%s' "${argv[index+1]}" "$marker_change"; exit 0 ;;
        esac
        return 0 ;;
      sh|bash|dash|zsh|ksh)
        [[ -z "$pending_heredoc_delimiter" ]] || pending_heredoc_executes_body=1
        return 0 ;;
      *) return 0 ;;
    esac
  done
}

# The scanner runs in a command substitution. The first match ends only that
# scan, leaving the original command intact for hashing and the handoff.
finish_simple_command() {
  shell_scan_finish_word
  inspect_git_words
  shell_words=(); shell_word_quotes=(); shell_word_dynamics=()
  shell_word_unquoted_dynamics=(); shell_word_unquoted_globs=()
  shell_word_redirections=(); shell_word_escapes=()
}

match=""
if [[ "$command" =~ ^[[:space:]]*git[[:space:]]+(commit|push)([[:space:]]|$) ]]; then
  match="${BASH_REMATCH[1]}"
else
  [[ -r "$lib_dir/shell-scan.sh" ]] || library_failure "$lib_dir/shell-scan.sh"
  # shellcheck source=../lib/shell-scan.sh
  source "$lib_dir/shell-scan.sh" || library_failure "$lib_dir/shell-scan.sh"
  recursive_scan_depth=0
  match="$(shell_scan_fragment "$command")" \
    || infrastructure_failure 'Cannot inspect the Git command.' 'Check shell-scan.sh and retry the same operation.'
fi
[[ -n "$match" ]] || exit 0
kind="${match%:origin}"

for required in git perl; do
  command -v "$required" >/dev/null 2>&1 \
    || infrastructure_failure "Required command $required is unavailable" "Restore $required on the host hook PATH and verify it is executable before retrying."
done

repo_root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
project_dir="${CLAUDE_PROJECT_DIR:-$repo_root}"
audit_file="$project_dir/.agents/state/last-audit.json"
handoff_file="$project_dir/.agents/state/last-audit-handoff.json"

# Check first: under `set -e`, sourcing a missing file exits 1 before any `||` runs.
for library in verdict-audit-state auditor-override-state subagent audit-task-file \
    audit-reflection audit-reflection-gate; do
  [[ -r "$lib_dir/$library.sh" ]] || library_failure "$lib_dir/$library.sh"
done
# shellcheck source=../lib/verdict-audit-state.sh
source "$lib_dir/verdict-audit-state.sh" || library_failure "$lib_dir/verdict-audit-state.sh"
# shellcheck source=../lib/auditor-override-state.sh
source "$lib_dir/auditor-override-state.sh" || library_failure "$lib_dir/auditor-override-state.sh"
# shellcheck source=../lib/subagent.sh
source "$lib_dir/subagent.sh" || library_failure "$lib_dir/subagent.sh"
# shellcheck source=../lib/audit-task-file.sh
source "$lib_dir/audit-task-file.sh" || library_failure "$lib_dir/audit-task-file.sh"
# shellcheck source=../lib/audit-reflection.sh
source "$lib_dir/audit-reflection.sh" || library_failure "$lib_dir/audit-reflection.sh"
# shellcheck source=../lib/audit-reflection-gate.sh
source "$lib_dir/audit-reflection-gate.sh" || library_failure "$lib_dir/audit-reflection-gate.sh"
# shellcheck source=../lib/audit-ledger.sh
source "$lib_dir/audit-ledger.sh" || library_failure "$lib_dir/audit-ledger.sh"
# Assigned by auditor_override_load_valid_grant; initialize the sourced public output
# explicitly so `set -u` and static analysis share the same boundary contract.
auditor_override_nonce_hash=""

branch="$(git -C "$repo_root" branch --show-current 2>/dev/null || echo '?')"
head="$(git -C "$repo_root" rev-parse HEAD 2>/dev/null || echo '?')"
# An audit report, and the handoff it answers, stays valid for 5 hours after it is
# written. The branch, HEAD, diff, command and subject bindings already reject a report
# that no longer describes what is being committed or pushed, so the age only retires
# reports from long-finished work.
max_age_seconds=18000
deny_max_bytes=8192
# The PreToolUse command text recorded in the handoff (see write_command_handoff).
# Same ceiling as the deny reason that will carry it back to the agent.
handoff_command_max_bytes=8192

push_diff_hash_from_command=""
if [[ "$kind" == "push" ]]; then
  push_diff_hash_from_command="$(verdict_audit_command_field "$command" pushed_diff_sha256)"
fi

current_diff_hash() {
  verdict_audit_diff_hash "$repo_root" "$kind" "$push_diff_hash_from_command"
}

diff_hash="$(current_diff_hash)"
command_hash="$(printf '%s' "$command" | verdict_audit_sha256)"
override_active=false
override_scope=""
override_epoch=""
hook_session_scope=""
hook_prompt_epoch=""
handoff_owner_pid=""
handoff_owner_start_token=""
handoff_document=""
handoff_mtime=""
handoff_selection=""
handoff_selected_identity=""
handoff_load_attempted=0
# Fields of the selected handoff, filled by load_handoff_document.
handoff_doc_branch="" handoff_doc_head="" handoff_doc_kind="" handoff_doc_diff_hash="" handoff_doc_command_hash=""
handoff_doc_owner_pid="" handoff_doc_owner_token=""
handoff_doc_override_scope="" handoff_doc_override_epoch="" handoff_doc_override_nonce=""
handoff_doc_lifecycle_scope=""

cleanup_handoff_selection() {
  if [[ -n "$handoff_selection" && -n "$handoff_selected_identity" ]]; then
    verdict_audit_unlink_if_identity \
      "$handoff_selection" "$handoff_selected_identity" 2>/dev/null || true
  fi
  handoff_selection=""
  handoff_selected_identity=""
}
trap cleanup_handoff_selection EXIT

read_override_epoch() {  # session scope
  local epoch_path="$project_dir/.agents/state/verdict-prompt-epoch.$1" epoch
  epoch="$(verdict_audit_read_single_record "$epoch_path" 2>/dev/null)" || return 1
  [[ "$epoch" =~ ^[1-9][0-9]*-[1-9][0-9]*-[0-9]+$ ]] || return 1
  printf '%s' "$epoch"
}

load_session_override() {
  local session_state session_scope epoch
  session_state="$(printf '%s' "$payload" | jq -r '
    if (.session_id | type) == "string" and (.session_id | length) > 0
    then "valid" else "absent" end
  ' 2>/dev/null || echo absent)"
  [[ "$session_state" == valid ]] || return 1
  session_scope="$(verdict_audit_scope_from_hook_payload \
    "$payload" "$repo_root" 2>/dev/null)" || return 1
  epoch="$(read_override_epoch "$session_scope" 2>/dev/null)" || return 1
  hook_session_scope="$session_scope"
  hook_prompt_epoch="$epoch"
  auditor_override_load_valid_grant "$repo_root" "$session_scope" "$epoch" || return 1
  override_scope="$session_scope"
  override_epoch="$epoch"
  override_active=true
}

load_handoff_document() {
  local snapshot body
  if (( handoff_load_attempted )); then
    [[ -n "$handoff_document" ]]
    return $?
  fi
  handoff_load_attempted=1
  handoff_selection="${handoff_file}.inspect-$$-${RANDOM:-0}"
  handoff_selected_identity="$(verdict_audit_link_no_clobber_identity \
    "$handoff_file" "$handoff_selection" 2>/dev/null)" \
    || handoff_selected_identity=""
  if [[ -z "$handoff_selected_identity" ]]; then
    handoff_selection=""
    return 1
  fi
  snapshot="$(verdict_audit_read_regular_state \
    "$handoff_selection" 65536 json 2>/dev/null)" || snapshot=""
  body=""
  if [[ "$snapshot" == *$'\n'* ]]; then
    handoff_mtime="${snapshot%%$'\n'*}"
    body="${snapshot#*$'\n'}"
  fi
  handoff_document="$(printf '%s' "$body" | jq -ecs \
    --argjson command_max "$handoff_command_max_bytes" '
    def exact_keys($wanted): (keys | sort) == ($wanted | sort);
    def bounded_line($bytes):
      type == "string" and utf8bytelength <= $bytes
      and (explode | all(. != 0 and . != 10 and . != 13));
    def scoped_epoch:
      (.session_scope | type == "string"
       and test("^git-[0-9a-f]{40}([0-9a-f]{24})?$"))
      and (.prompt_epoch | type == "string"
           and test("^[1-9][0-9]*-[1-9][0-9]*-[0-9]+$"));
    def lifecycle:
      . == null or (type == "object"
        and exact_keys(["session_scope", "prompt_epoch"]) and scoped_epoch);
    def override:
      . == null or (type == "object"
        and exact_keys(["session_scope", "prompt_epoch", "nonce_hash"]) and scoped_epoch
        and (.nonce_hash | type == "string" and test("^[0-9a-f]{64}$")));
    if length == 1 and (.[0] | type) == "object"
       and (.[0] | exact_keys(["branch", "head", "command_kind", "diff_hash",
            "command_hash", "command", "owner", "override", "lifecycle"]))
       and (.[0].branch | bounded_line(4096))
       and (.[0].head | type == "string"
            and test("^[0-9a-f]{40}([0-9a-f]{24})?$|^\\?$"))
       and (.[0].command_kind == "commit" or .[0].command_kind == "push")
       and (.[0].diff_hash | type == "string" and test("^[0-9a-f]{64}$"))
       and (.[0].command_hash | type == "string" and test("^[0-9a-f]{64}$"))
       and (.[0].command == null
            or (.[0].command | type == "string" and utf8bytelength <= $command_max
                and (explode | all(. != 0))))
       and (.[0].owner | type == "object"
            and exact_keys(["pid", "start_token"])
            and (.pid | type == "number" and . > 0 and floor == .)
            and (.start_token | type == "string"
                 and test("^cksum-[0-9]+-[0-9]+$")))
       and (.[0].override | override)
       and (.[0].lifecycle | lifecycle)
    then .[0] else empty end
  ' 2>/dev/null || true)"
  if [[ -z "$handoff_document" || ! "$handoff_mtime" =~ ^[0-9]+$ ]]; then
    handoff_document=""
    cleanup_handoff_selection
    return 1
  fi
  # Every field but `command` is a single line after the schema check above, so one
  # jq pass fills them all; `command` may span lines and is read where it is used.
  {
    IFS= read -r handoff_doc_branch; IFS= read -r handoff_doc_head; IFS= read -r handoff_doc_kind
    IFS= read -r handoff_doc_diff_hash; IFS= read -r handoff_doc_command_hash
    IFS= read -r handoff_doc_owner_pid; IFS= read -r handoff_doc_owner_token
    IFS= read -r handoff_doc_override_scope; IFS= read -r handoff_doc_override_epoch
    IFS= read -r handoff_doc_override_nonce
    # The lifecycle epoch is read past: the handoff binds its Git subject (#756).
    IFS= read -r handoff_doc_lifecycle_scope; IFS= read -r _
  } < <(printf '%s' "$handoff_document" | jq -r '
    .branch, .head, .command_kind, .diff_hash, .command_hash,
    .owner.pid, .owner.start_token,
    .override.session_scope // "", .override.prompt_epoch // "", .override.nonce_hash // "",
    .lifecycle.session_scope // "", .lifecycle.prompt_epoch // ""')
}

# True when the loaded handoff names the current branch, HEAD, and command kind; with
# `diff`, also the current diff hash.
handoff_binds_current() { # [diff]
  [[ "$handoff_doc_branch" == "$branch" && "$handoff_doc_head" == "$head" \
     && "$handoff_doc_kind" == "$kind" ]] || return 1
  [[ "${1:-}" != diff || "$handoff_doc_diff_hash" == "$diff_hash" ]]
}

handoff_is_fresh() {
  local handoff_age=$(( $(date +%s) - handoff_mtime ))
  (( handoff_age >= 0 && handoff_age <= max_age_seconds ))
}

load_handoff_owner() {
  load_handoff_document || return 1
  verdict_audit_process_has_ancestor \
    "$handoff_doc_owner_pid" "$handoff_doc_owner_token" || return 1
  handoff_owner_pid="$handoff_doc_owner_pid"
  handoff_owner_start_token="$handoff_doc_owner_token"
}

load_handoff_override() {
  load_handoff_owner || return 1
  handoff_binds_current && [[ "$handoff_doc_override_nonce" =~ ^[0-9a-f]{64}$ ]] || return 1
  auditor_override_load_valid_grant \
    "$repo_root" "$handoff_doc_override_scope" "$handoff_doc_override_epoch" || return 1
  [[ "$auditor_override_nonce_hash" == "$handoff_doc_override_nonce" ]] || return 1
  override_scope="$handoff_doc_override_scope"
  override_epoch="$handoff_doc_override_epoch"
  override_active=true
}

load_handoff_lifecycle() {
  local current_epoch
  load_handoff_owner || return 1
  [[ -n "$handoff_doc_lifecycle_scope" ]] && handoff_binds_current || return 1
  # The handoff binds the Git subject, so a later prompt keeps its audit context (#756).
  current_epoch="$(read_override_epoch "$handoff_doc_lifecycle_scope" 2>/dev/null)" || return 1
  hook_session_scope="$handoff_doc_lifecycle_scope"
  hook_prompt_epoch="$current_epoch"
}

if [[ -n "${GITHOOK_DELEGATED:-}" ]]; then
  load_handoff_lifecycle 2>/dev/null || true
  load_handoff_override 2>/dev/null || true
else
  # Hook commands run in a short-lived launcher child. The launcher disappears before
  # git starts, while its parent is the task runner shared by both command trees.
  handoff_owner_pid="$(ps -p "$PPID" -o ppid= 2>/dev/null)" \
    || infrastructure_failure 'Cannot determine agent origin with ps.' 'Restart the current host launcher and verify that its parent process is visible.'
  handoff_owner_pid="${handoff_owner_pid//[[:space:]]/}"
  [[ "$handoff_owner_pid" =~ ^[1-9][0-9]*$ ]] || handoff_owner_pid="$PPID"
  handoff_owner_start_token="$(verdict_audit_process_start_token "$handoff_owner_pid" 2>/dev/null)" \
    || infrastructure_failure 'Could not bind Git handoff ownership to a live process.' 'Restart the current host launcher and verify its PID/start token before retrying.'
  load_session_override 2>/dev/null || true
fi

# Derive lifecycle ownership even when no override grant exists yet. The denied
# attempt records this context in the handoff; native SubagentStart or the headless
# runner starts the 30-second clock only when the actual auditor begins.
if [[ -z "$hook_session_scope" && -z "${GITHOOK_DELEGATED:-}" ]]; then
  hook_session_scope="$(verdict_audit_scope_from_hook_payload \
    "$payload" "$repo_root" 2>/dev/null)" || hook_session_scope=""
  if [[ -n "$hook_session_scope" ]]; then
    hook_prompt_epoch="$(read_override_epoch "$hook_session_scope" 2>/dev/null)" \
      || hook_prompt_epoch=""
  fi
fi

recovery_remaining=1
retry_local_recovery() {
  (( recovery_remaining > 0 )) || return 1
  recovery_remaining=0
}

block_git() { # action, reason, parent action, completion condition
  local action="$1" reason="$2" next="$3" complete="$4" reason_bytes
  printf -v reason 'Next action: %s\nOwner: parent agent\nReason: %s\nNext step: %s\nResume when: %s' \
    "$action" "$reason" "$next" "$complete"
  reason_bytes="$(LC_ALL=C printf '%s' "$reason" | wc -c | tr -d ' ')"
  if (( reason_bytes > deny_max_bytes )); then
    if [[ "$action" == stop ]]; then
      reason=$'Next action: stop\nOwner: parent agent\nReason: user Stop or audit budget exhausted; details exceed the 8192-byte safety limit.\nNext step: end this retry chain and report unresolved history; do not launch or reset attempts.\nResume when: the user explicitly authorizes a new course of work.'
    elif [[ "$action" == wait ]]; then
      reason="Next action: wait
Owner: parent agent
Reason: pending lifecycle or managed choice; details exceed the 8192-byte safety limit.
Next step: read the existing worker/choice records for $hook_session_scope under $project_dir/.agents/state; finish that pending step without launching another worker.
Resume when: its existing lifecycle or choice resolves."
    else
      next="$(subagent_prompt audit/commit-push-oversized "$tooling_root")" \
        || infrastructure_failure 'Oversized-response prompt unavailable' 'Restore .agents/prompts/audit/commit-push-oversized.md from this plugin version.'
      reason="Next action: recover
Owner: parent agent
Reason: rendered instruction exceeds the 8192-byte safety limit.
Next step: $next
Resume when: an equivalent bounded invocation can be audited."
    fi
  fi
  jq -nc --arg r "$reason" '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $r
    }
  }'
  exit 0
}

write_command_handoff() {
  # The state dir is gitignored, so it does not exist in a fresh clone and the
  # redirect below would fail before jq ever ran.
  mkdir -p "$(dirname "$handoff_file")" 2>/dev/null || true
  local override_json='null' lifecycle_json='null'
  [[ "$handoff_owner_pid" =~ ^[1-9][0-9]*$ \
     && "$handoff_owner_start_token" =~ ^cksum-[0-9]+-[0-9]+$ ]] || return 1
  if [[ "$override_active" == true ]]; then
    override_json="$(jq -nc --arg scope "$override_scope" --arg epoch "$override_epoch" \
      --arg nonce "$auditor_override_nonce_hash" \
      '{session_scope:$scope,prompt_epoch:$epoch,nonce_hash:$nonce}')"
  fi
  if [[ -n "$hook_session_scope" && -n "$hook_prompt_epoch" ]]; then
    lifecycle_json="$(jq -nc --arg scope "$hook_session_scope" \
      --arg epoch "$hook_prompt_epoch" \
      '{session_scope:$scope,prompt_epoch:$epoch}')"
  fi
  # git hands pre-commit no arguments, so the delegated gate only ever sees the
  # placeholder `git commit`. Record the command this layer DID see so that gate can
  # name it in its re-audit instruction (recover_handoff_command). Pushes need no
  # copy: pre-push rebuilds its exact synthetic command from ref-update stdin.
  # Oversized text stays null — the deny reason could not carry it back anyway.
  local command_json='null' command_bytes
  command_bytes="$(LC_ALL=C printf '%s' "$command" | wc -c | tr -d ' ')"
  if [[ "$kind" == "commit" ]] && (( command_bytes <= handoff_command_max_bytes )); then
    command_json="$(printf '%s' "$command" | jq -Rs .)"
  fi
  jq -nc \
    --arg branch "$branch" \
    --arg head "$head" \
    --arg command_kind "$kind" \
    --arg diff_hash "$diff_hash" \
    --arg command_hash "$command_hash" \
    --argjson command "$command_json" \
    --argjson owner_pid "$handoff_owner_pid" \
    --arg owner_start_token "$handoff_owner_start_token" \
    --argjson override "$override_json" \
    --argjson lifecycle "$lifecycle_json" \
    '{branch:$branch, head:$head, command_kind:$command_kind, diff_hash:$diff_hash,
      command_hash:$command_hash, command:$command,
      owner:{pid:$owner_pid,start_token:$owner_start_token},
      override:$override, lifecycle:$lifecycle}' \
    | verdict_audit_write_atomic "$handoff_file"
}

allow_override() {
  local boundary="${kind}-pretool"
  [[ -n "${GITHOOK_DELEGATED:-}" ]] && boundary="${kind}-preflight"
  if ! auditor_override_log_use "$repo_root" "$override_scope" "$boundary" \
      "$diff_hash" >/dev/null 2>&1; then
    block_git recover "Auditor override evidence could not be recorded; git ${kind} remains gated." \
      "Check access and the existing override record under $project_dir/.agents/state/auditor-control; preserve the grant and retry its evidence write." \
      'The current grant validates and its evidence write succeeds.'
  fi
  jq -nc --arg kind "$kind" '{hookSpecificOutput:{hookEventName:"PreToolUse",
    additionalContext:("OVERRIDDEN BY USER: " + $kind + " auditor skipped for this prompt; no PASS verdict was created.")}}'
  exit 0
}

valid_handoff_command_hash() {
  load_handoff_owner && handoff_binds_current diff && handoff_is_fresh || return 1
  printf '%s' "$handoff_doc_command_hash"
}

# Recover the command the agent actually ran from the PreToolUse handoff. Bound like
# the hash bridge above — same live owner process, branch, HEAD, kind, age — but NOT
# to diff_hash: `git add && git commit` in one tool call stages after the handoff was
# written, and the dossier is bound to the staged diff separately by validate_audit.
# Text that does not hash to command_hash is a tampered or foreign handoff: ignore it
# and let the caller fall back to the placeholder (closed over open).
recover_handoff_command() {
  local recovered
  load_handoff_owner || return 1
  recovered="$(printf '%s' "$handoff_document" \
    | jq -r 'if (.command | type) == "string" then .command else empty end')"
  [[ -n "$recovered" ]] && handoff_binds_current && handoff_is_fresh || return 1
  [[ "$(printf '%s' "$recovered" | verdict_audit_sha256)" == "$handoff_doc_command_hash" ]] || return 1
  printf '%s' "$recovered"
}

# ── Re-audit instruction ─────────────────────────────────────────────────────
# One instruction, naming the calling host's route — or every route when that host
# cannot be named. The choice comes from the plugin root the host injects into this
# hook's own environment, never from a marker the session exports to every child: the
# latter reports what launched the process tree rather than who is calling here.
# .agents/lib/hook-host.sh carries which signals qualify and which only look like it.
#
# Under the git-level gate `$command` is the placeholder pre-commit synthesized, not
# what the agent typed. Name the real one from the handoff whenever it can be bound;
# otherwise say so, because a dossier audited against the placeholder can never bind
# a subject and commit-msg will reject it.
audit_target_command="$command"
target_command_note=""
if [[ -n "${GITHOOK_DELEGATED:-}" && "$kind" == "commit" ]]; then
  if recovered_command="$(recover_handoff_command 2>/dev/null)"; then
    audit_target_command="$recovered_command"
  else
    target_command_note="$(subagent_prompt audit/commit-push-target-note "$tooling_root")" \
      || infrastructure_failure 'Target-command prompt unavailable' 'Restore .agents/prompts/audit/commit-push-target-note.md.'
    target_command_note=$'\n\n'"$target_command_note"
  fi
fi
parent_session_id="$(printf '%s' "$payload" | jq -r '
  if (.session_id | type) == "string" then .session_id else empty end' 2>/dev/null)" || parent_session_id=""
parent_session_id="${parent_session_id:-${CODEX_THREAD_ID:-}}"
task_input_json="$(jq -nc \
  --arg operation_kind "$kind" \
  --arg repo_root "$repo_root" \
  --arg expected_branch "$branch" \
  --arg expected_head "$head" \
  --arg dossier_path "$audit_file" \
  --arg target_command "$audit_target_command" \
  --arg parent_session_id "$parent_session_id" \
  --arg parent_host "$(hook_host_kind)" \
  --arg audit_started_at "$(date +%s)" \
  '{operation_kind:$operation_kind, repo_root:$repo_root,
    expected_branch:$expected_branch, expected_head:$expected_head,
    dossier_path:$dossier_path, target_command:$target_command,
    parent_session_id:$parent_session_id, parent_host:$parent_host,
    audit_started_at:$audit_started_at}')"
reflection_context=""
# This route can launch the referee, so a stalled loop reaches it before the human question.
export AUDIT_REFEREE_ROUTE=1
# History is keyed by its subject, not the prompt epoch, so prompts never orphan it (#756).
if [[ -n "$hook_session_scope" && -n "$hook_prompt_epoch" ]]; then
  reflection_context="$(jq -nc --arg root "$(cd "$repo_root" && pwd -P)" \
    --arg session "$hook_session_scope" --arg branch "${branch:-HEAD}" --arg kind "$kind" \
    '{repo_root:$root,session:$session,branch:$branch,gate:$kind}')"
  task_input_json="$(jq -c --arg context "$reflection_context" \
    --arg cli "$tooling_root/scripts/audit-reflection-gate.sh" \
    '. + {history_context:$context,history_cli:$cli}' <<<"$task_input_json")"
fi
printf -v headless_command \
  'AUDITOR_SESSION_SCOPE=%q AUDITOR_PROMPT_EPOCH=%q CODEX_COMMIT_PUSH_AUDIT_MODE=agentic bash %q %q %q' \
  "$hook_session_scope" "$hook_prompt_epoch" \
  "$tooling_root/.agents/hooks/audit/run-commit-push-audit.sh" "$kind" '<target command>'
headless_command+=$'\n    (set CODEX_BIN if the default codex command is not usable)'
if ! audit_criteria="$(subagent_prompt audit/commit-push-criteria "$tooling_root" "plugin_root=$tooling_root")" \
   || [[ "$audit_criteria" != *[![:space:]]* ]]; then
  infrastructure_failure 'Cannot load nonempty commit-push-criteria prompt' 'Restore .agents/prompts/audit/commit-push-criteria.md and validate its prompt contract.'
fi

audit_timeout="$(subagent_timed_timeout COMMIT_PUSH_AUDITOR_TIMEOUT \
  "${COMMIT_PUSH_AUDITOR_TIMEOUT:-900}" 9999)" \
  || infrastructure_failure 'Invalid COMMIT_PUSH_AUDITOR_TIMEOUT' 'Correct the reported timeout configuration and rerun its validator.'
audit_criteria+=$'\n\n'"$(subagent_prompt audit/deadline-policy "$tooling_root")" \
  || infrastructure_failure 'Deadline policy prompt unavailable' 'Restore .agents/prompts/audit/deadline-policy.md.'

# The hook owns the history attempt so an auditor that stops early cannot leave it
# open or unbound. It is prepared only where an auditor is requested; a passing
# dossier never opens one, and repeated denies for one binding reuse the open attempt.
# The binding omits the commit subject: the dossier and commit-msg hook still bind it.
prepare_audit_attempt() {  # task input JSON -> task input JSON with attempt fields
  local input="$1" binding tree request link
  audit_worker_idle || return 2
  binding="$(jq -nc --arg branch "$branch" --arg head "$head" --arg kind "$kind" \
    --arg diff "$diff_hash" --arg command "$(printf '%s' "$audit_target_command" | verdict_audit_sha256)" \
    '{branch:$branch,head:$head,command_kind:$kind,diff_hash:$diff,command_hash:$command}')" || return 2
  if [[ "$kind" == commit ]]; then
    tree="$(git -C "$repo_root" write-tree)" || return 2
  else
    tree="$(git -C "$repo_root" rev-parse 'HEAD^{tree}')" || return 2
  fi
  audit_reflection_cancel_open "$reflection_context" \
    "Superseded: the change no longer matches this attempt" "$binding" || return 2
  request="$(audit_reflection_gate "$reflection_context" prepare "" "$(jq -nc \
    --argjson binding "$binding" --arg tree "$tree" --arg command "$audit_target_command" \
    --argjson deadline "$(( $(date +%s) + audit_timeout ))" \
    '{binding:$binding,snapshot:{tree:$tree,command:$command},deadline:$deadline}')")" || return 2
  audit_worker_idle || return 2
  # SubagentStop reads this link to check the dossier and close the attempt.
  link="$(auditor_override_control_dir "$(jq -r .repo_root <<<"$reflection_context")")" || return 2
  mkdir -p "$link" || return 2
  jq -nc --argjson context "$reflection_context" --argjson request "$request" \
    --arg dossier "$audit_file" \
    '{context:$context,attempt_id:$request.attempt_id,dossier_path:$dossier,deadline:($request.deadline // 0),host_agent_id:""}' \
    | verdict_audit_write_atomic "$link/audit-task.$hook_session_scope.commit-push-auditor.json" || return 2
  jq -c --argjson request "$request" \
    '. + {attempt_id:$request.attempt_id,history_path:$request.history_path}' <<<"$input"
}

audit_instruction() {
  local input="$task_input_json" task instruction
  if ! grep -qF 'Audit input v1 declaration.' "$tooling_root/.claude/agents/commit-push-auditor.md"; then
    printf 'audit-task: missing or incompatible commit-push-auditor specification\n' >&2
    return 2
  fi
  if [[ -n "$compatibility_base" ]]; then
    local candidate="$head"
    if [[ "$kind" == commit ]]; then candidate="$(git -C "$repo_root" write-tree)" || return 2; fi
    input="$(jq -c --arg base "$compatibility_base" --arg head "$head" --arg kind "$kind" \
      --arg candidate "$candidate" \
      '. + {api_source_json:({kind:$kind,base:$base,head:$head,candidate:$candidate} | tojson)}' \
      <<<"$input")" || return 2
  fi
  if [[ -n "$reflection_context" ]]; then
    input="$(prepare_audit_attempt "$input")" || return 2
  fi
  local referee_findings=""
  if [[ -n "$reflection_context" ]]; then
    referee_findings="$(audit_reflection_gate "$reflection_context" inspect | jq -c -L "$tooling_root/.agents/lib" '
      include "audit-reflection-contract"; .state | if audit_referee_due then
        [.registry[] | select(.status | IN("open","not_assessed")) | {id,invariant,behavior,criterion,evidence}]
      else empty end')" || return 2
  fi
  if [[ -n "$referee_findings" ]]; then
    task="$(subagent_audit_prompt audit/commit-push-referee "$tooling_root" "$input" \
      "referee_findings_json=${referee_findings}")" || return 2
  else
    task="$(subagent_audit_prompt audit/commit-push-task "$tooling_root" "$input" \
      "audit_criteria=${audit_criteria}")" || return 2
  fi
  task+=$'\n\n'"$(subagent_prompt audit/dossier-validation "$tooling_root" \
    "validator_json=$(jq -nc --arg path "$tooling_root/scripts/validate-audit-dossier.sh" '{path:$path}')")" || return 2
  # Claim check: the deny reason carries a pointer, never the task text,
  # so findings, session paths, and routes cannot push it past the safety cap.
  local pointer read_command
  pointer="$(audit_task_file_write "$project_dir/.agents/state" "$task")" || return 2
  printf -v read_command 'bash %q %q %q %q' "$tooling_root/scripts/read-audit-task.sh" \
    "$(jq -r .path <<<"$pointer")" "$(jq -r .sha256 <<<"$pointer")" "$(jq -r .bytes <<<"$pointer")"
  task="$(subagent_prompt audit/commit-push-task-file "$tooling_root" \
    "task_file_json=$pointer" "read_command=$read_command")" || return 2
  instruction="$(subagent_instruction \
    --agent commit-push-auditor \
    --root "$tooling_root" \
    --description 'CLAUDE.md audit' \
    --artifact "$audit_file" \
    --task "$task" \
    --headless "$headless_command")" || return 2
  subagent_prompt audit/commit-push-retry "$tooling_root" \
    "instruction=$instruction" "target_command_note=$target_command_note"
}

gate_checkpoint() {
  [[ -n "$reflection_context" ]] || return 0
  local result action path instruction
  while ! result="$(audit_reflection_gate "$reflection_context" next-action 2>&1)"; do
    if retry_local_recovery; then continue; fi
    block_git wait "Audit history/checkpoint remains unreadable after one reread: $result" \
      "Preserve the reported state and mutex under $project_dir/.agents/state; restore read/write access or verified history evidence before retrying. Never delete history or reset counters." \
      'The same scoped history validates and its transition lease can be acquired.'
  done
  action="$(jq -r '.action // empty' <<<"$result")"
  path="$(jq -r '.state_path // empty' <<<"$result")"
  case "$action" in
    continue) return 0 ;;
    stop) block_git stop "$(jq -r .reason <<<"$result")" \
      "End this retry chain; report unresolved findings from $path. Do not prepare, launch, or reset audit history." \
      'Only explicit user direction can start a new course of work.' ;;
    reflect)
      instruction="$(subagent_prompt audit/commit-push-reflection-required "$tooling_root" \
        "history_path=$path" "tooling_root=$tooling_root")" \
        || infrastructure_failure 'Reflection prompt unavailable' 'Restore .agents/prompts/audit/commit-push-reflection-required.md.'
      block_git reflect "$(jq -r .reason <<<"$result")" "$instruction" \
        'The existing reflection validator accepts this history; retry Git automatically.' ;;
    wait) block_git wait 'The existing audit decision is pending.' "$(jq -r .reason <<<"$result")" \
      'The existing managed choice or its existing fallback resolves; preserve its timer.' ;;
    *) block_git wait "Invalid checkpoint result for $path" \
      'Restore the matching checkpoint adapter and validate its structured result; preserve all history.' \
      'The owner returns a valid action for the current history.' ;;
  esac
}

audit_worker_state() {
  [[ -n "$reflection_context" ]] || { printf '%s\n' '{"state":"idle"}'; return; }
  CLAUDE_PROJECT_DIR="$repo_root" bash "$tooling_root/.agents/hooks/auditor-control.sh" \
    inspect-scope "$hook_session_scope" commit-push-auditor
}

audit_worker_idle() {
  local worker
  worker="$(audit_worker_state)" || return 2
  [[ "$(jq -r .state <<<"$worker")" == idle ]]
}

require_idle_worker() {
  local worker
  while ! worker="$(audit_worker_state 2>&1)"; do
    if retry_local_recovery; then continue; fi
    block_git wait "Auditor lifecycle cannot be validated: $worker" \
      "Preserve the active, pending-stop, and task records for $hook_session_scope under $project_dir/.agents/state/auditor-control; restore validated state and access before retrying." \
      'The lifecycle owner can inspect the scope without guessing or erasing records.'
  done
  [[ "$(jq -r .state <<<"$worker")" != idle ]] || return 0
  block_git wait "An auditor still owns an unfinished lifecycle: $worker" \
    'Wait through the host task-status/wait route for that worker and its terminal hook delivery; retry Git automatically afterward. If the host reports termination but the record persists, reconcile that terminal evidence through the existing lifecycle owner before retrying; do not replace the task link or launch another auditor.' \
    'The existing worker has completed teardown and the same-scope lifecycle inspection is idle.'
}

deny_with_audit() {  # reason preceding the auditor instruction
  local instruction
  gate_checkpoint
  require_idle_worker
  while ! instruction="$(audit_instruction 2>&1)"; do
    gate_checkpoint
    require_idle_worker
    if retry_local_recovery; then continue; fi
    block_git wait "Audit request preparation failed after one retry: $instruction" \
      "Preserve $project_dir/.agents/state/audit-history-* and auditor-control/audit-task.$hook_session_scope.commit-push-auditor.json; repair the named input, permissions, or writer failure and validate that same history before retrying." \
      'The bound attempt and task link can be persisted without resetting evidence.'
  done
  require_idle_worker
  block_git audit "$1" "$instruction" 'A fresh bound audit passes existing acceptance checks; retry the original Git command.'
}

validate_audit() {
  local consume_on_pass="${1:-consume}"

  while :; do
  if [[ "$(git -C "$repo_root" rev-parse HEAD)" != "$head" \
      || "$(git -C "$repo_root" branch --show-current)" != "$branch" \
      || "$(current_diff_hash)" != "$diff_hash" ]]; then
    block_git recover 'The candidate changed during audit selection.' \
      'Retry the original Git operation against the current candidate so all bindings are recomputed.' \
      'The selected dossier and live branch, HEAD, and diff agree.'
  fi
  if [[ ! -r "$audit_file" ]]; then
    deny_with_audit "No CLAUDE.md audit found for this change."
  fi

  local audit_branch audit_head audit_kind audit_diff_hash audit_command_hash
  local audit_commit_subject_hash audit_verdict audit_mtime now_epoch age advisories findings
  local additional_context additional_context_bytes audit_snapshot audit_json audit_document
  local audit_selection selected_identity consume_status=0 handoff_consume_status=0
  local finding_count advisory_count saved_findings findings_summary
  audit_selection="${audit_file}.inspect-$$-${RANDOM:-0}"
  selected_identity="$(verdict_audit_link_no_clobber_identity \
    "$audit_file" "$audit_selection" 2>/dev/null)" || selected_identity=""
  if [[ -z "$selected_identity" ]]; then
    if retry_local_recovery; then continue; fi
    block_git wait "Cannot select a stable regular dossier at $audit_file after one retry." \
      'Preserve the existing entry; repair its type/access or finish the current writer, then retry selection.' \
      'The dossier can be selected through the existing identity checks.'
  fi
  audit_snapshot="$(verdict_audit_read_json_snapshot \
    "$audit_selection" 2>/dev/null)" || audit_snapshot=""
  audit_json=""
  if [[ "$audit_snapshot" == *$'\n'* ]]; then
    audit_mtime="${audit_snapshot%%$'\n'*}"
    audit_json="${audit_snapshot#*$'\n'}"
  fi
  audit_document="$(printf '%s' "$audit_json" | jq -ecs -L "$tooling_root/.agents/lib" '
    include "audit-dossier";
    audit_dossier_normalize_git |
    select(if .verdict == "FAIL" then (.findings | length) > 0 else (.findings | length) == 0 end)
  ' 2>/dev/null || true)"
  if [[ -z "$audit_document" || ! "$audit_mtime" =~ ^[0-9]+$ ]]; then
    rm -f "$audit_selection"
    deny_with_audit "Existing audit is malformed or exceeds its safety limits; re-audit is required."
  fi
  audit_branch="$(printf '%s' "$audit_document" | jq -r '.branch')"
  audit_head="$(printf '%s' "$audit_document" | jq -r '.head')"
  audit_kind="$(printf '%s' "$audit_document" | jq -r '.command_kind')"
  audit_diff_hash="$(printf '%s' "$audit_document" | jq -r '.diff_hash')"
  audit_command_hash="$(printf '%s' "$audit_document" | jq -r '.command_hash')"
  audit_commit_subject_hash="$(printf '%s' "$audit_document" | jq -r '.commit_subject_hash')"
  audit_verdict="$(printf '%s' "$audit_document" | jq -r '.verdict')"
  local api_candidate="$head"
  if [[ -n "$compatibility_base" && "$kind" == commit ]]; then
    api_candidate="$(git -C "$repo_root" write-tree)" || api_candidate=''
  fi
  if ! jq -e --arg base "$compatibility_base" --arg head "$head" --arg kind "$kind" \
      --arg candidate "$api_candidate" \
      '(.api_source // null) == (if $base == "" then null
        else {kind:$kind,base:$base,head:$head,candidate:$candidate} end)' <<<"$audit_document" >/dev/null; then
    rm -f "$audit_selection"
    deny_with_audit "OpenAPI audit evidence does not match the current comparison source."
  fi
  if [[ "$kind" == "push" && ! "$push_diff_hash_from_command" =~ ^[0-9a-f]{64}$ ]]; then
    rm -f "$audit_selection"
    block_git recover 'Push audits must bind real pre-push ref-update stdin via pushed_diff_sha256.' \
      'Retry the push through the installed Git pre-push gate; let Git supply the exact ref-update input. Do not reconstruct it.' \
      'The pre-push route provides a bound audit for those actual ref updates.'
  fi

  now_epoch="$(date +%s)"
  age=$(( now_epoch - audit_mtime ))

  local command_bound=0 handoff_command_hash=""
  if [[ -n "${GITHOOK_DELEGATED:-}" && "$kind" == "commit" ]]; then
    # Resolved before deciding so the mismatch report below shows the real bridge
    # state instead of `none` whenever the direct comparison happened to settle it.
    handoff_command_hash="$(valid_handoff_command_hash 2>/dev/null || true)"
  fi
  if [[ "$audit_command_hash" == "$command_hash" ]]; then
    command_bound=1
  elif [[ -n "${GITHOOK_DELEGATED:-}" && "$kind" == "commit" ]]; then
    # Only commits may bridge from the PreToolUse command to git's later hooks:
    # commit-msg verifies the final subject before consuming the audit. Pushes
    # must bind to the detailed pre-push command, including ref-update stdin.
    if [[ -n "$handoff_command_hash" && "$audit_command_hash" == "$handoff_command_hash" ]]; then
      command_bound=1
    elif [[ -n "$audit_commit_subject_hash" ]]; then
      # Git exposes the real commit message later. The commit-msg hook compares
      # this audited subject hash against the message file before consuming.
      command_bound=1
    fi
  fi

  if [[ "$audit_branch" != "$branch" ]] || \
     [[ "$audit_head" != "$head" ]] || \
     [[ "$audit_kind" != "$kind" ]] || \
     [[ "$audit_diff_hash" != "$diff_hash" ]] || \
     [[ "$command_bound" != 1 ]] || \
     (( age < 0 || age > max_age_seconds )); then
    rm -f "$audit_selection"
    deny_with_audit "Existing audit does not match current state:
  audit.branch=${audit_branch}  current=${branch}
  audit.head=${audit_head}      current=${head}
  audit.command_kind=${audit_kind}  current=${kind}
  audit.diff_hash=${audit_diff_hash}  current=${diff_hash}
  audit.command_hash=${audit_command_hash}  current=${command_hash}
  handoff.command_hash=${handoff_command_hash:-none}
  audit age: ${age}s (max ${max_age_seconds}s)

Re-audit is required."
  fi
  if [[ -n "$reflection_context" ]]; then
    local history_id
    history_id="$(jq -r '.history_review.attempt_id // empty' <<<"$audit_document")"
    if ! audit_reflection_gate "$reflection_context" record "$history_id" "$audit_document" >/dev/null; then
      rm -f "$audit_selection"
      deny_with_audit "The audit did not reconcile current history; verification remains incomplete."
    fi
  fi

  # `findings` blocks, `advisories` never does. Two arrays rather than a per-finding
  # severity: a severity field would need a default, and a wrong default downgrades
  # real findings.
  advisories="$(printf '%s' "$audit_document" \
    | jq -r '.advisories[] | "  ~ " + .' 2>/dev/null || echo '')"

  if [[ "$audit_verdict" == "REFEREE" ]]; then
    rm -f "$audit_selection"
    deny_with_audit "A referee rechecked the repeated findings; its result is recorded and is not a verdict.
${advisories:+Retracted findings:
${advisories}
}Reflect on the findings it upheld; an ordinary audit must still pass."
  fi

  forced_continuation=""
  if [[ "$audit_verdict" != "PASS" ]]; then
    findings="$(printf '%s' "$audit_document" \
      | jq -r '.findings[]? | "  - " + .' 2>/dev/null || echo '')"
    rm -f "$audit_selection"
    # Claim check: findings have no count limit, so the reason names a
    # saved copy instead of pasting them; the relaunched auditor replaces the dossier.
    finding_count="$(jq '.findings | length' <<<"$audit_document" 2>/dev/null || echo '?')"
    advisory_count="$(jq '.advisories | length' <<<"$audit_document" 2>/dev/null || echo '?')"
    if saved_findings="$(audit_task_file_write "$project_dir/.agents/state" "Findings:
${findings}
${advisories:+Advisories (NOT blocking — do not re-audit for these alone):
${advisories}
}")"; then
      findings_summary="${finding_count} finding(s) and ${advisory_count} advisory(ies), saved in $(jq -r .path <<<"$saved_findings")"
    else
      findings_summary="${finding_count} finding(s) and ${advisory_count} advisory(ies), in $audit_file"
    fi
    if [[ -z "$reflection_context" ]]; then
      block_git recover "A matching FAIL requires a session-bound retry lifecycle: ${findings_summary}." \
        'Retry through the current Claude Code or Codex hook route with its real session and prompt epoch; preserve the FAIL and test receipts.' \
        'The existing history owner can enforce reflection, Stop, and the retry budget.'
    fi
    # A stuck loop with only high findings proceeds as UNRESOLVED (design #563).
    forced_state="$(audit_reflection_gate "$reflection_context" inspect | jq -c -L "$tooling_root/.agents/lib" '
      include "audit-reflection-contract"; .state | select(audit_forced_continuation_due)')" || forced_state=""
    if [[ -n "$forced_state" ]]; then
      audit_ledger_record "$project_dir" "$forced_state" "$branch" "$head" \
        || block_git recover "The unresolved-findings ledger could not be written; git ${kind} remains gated." \
          "Repair access to $(audit_ledger_path "$project_dir"), then retry the original Git operation." \
          'The ledger records the open findings for this attempt.'
      forced_continuation="UNRESOLVED: ${kind} proceeds with ${findings_summary}; the loop is stuck and every open finding is high.
They are recorded in $(audit_ledger_path "$project_dir"). List them in your final reply; the pull request needs each as gate@head7:ID under ## Unresolved findings."
      audit_verdict=UNRESOLVED
    else
      deny_with_audit "CLAUDE.md audit FAILED on branch '${branch}': ${findings_summary}.
Read them, then reassess each finding with current evidence; a code change or newer test receipt is not required merely to request review."
    fi
  fi

  gate_checkpoint
  if [[ "$consume_on_pass" == "consume" ]]; then
    verdict_audit_unlink_if_identity \
      "$audit_file" "$selected_identity" 2>/dev/null || consume_status=$?
    if (( consume_status != 0 )); then
      rm -f "$audit_selection"
      if retry_local_recovery; then continue; fi
      block_git wait "Dossier consumption still conflicts at $audit_file after reselection." \
        'Wait for the overlapping consumer/writer to finish, then retry the original Git operation; never restore a consumed PASS.' \
        'A fresh bound selection can be consumed exactly once.'
    fi
    if [[ -n "$handoff_selected_identity" ]]; then
      handoff_consume_status=0
      verdict_audit_unlink_if_identity \
        "$handoff_file" "$handoff_selected_identity" 2>/dev/null \
        || handoff_consume_status=$?
      if (( handoff_consume_status != 0 )); then
        rm -f "$audit_selection"
        cleanup_handoff_selection
        handoff_load_attempted=0
        if retry_local_recovery; then
          load_handoff_document && continue
          block_git wait "Command handoff at $handoff_file is missing or invalid after its PASS was consumed." \
            'Retry the original Git operation through the live host; obtain a fresh audit because the earlier PASS was consumed.' \
            'Both a fresh bound dossier and its command handoff can be consumed safely.'
        fi
        block_git wait "Command handoff consumption still conflicts at $handoff_file." \
          'Let the overlapping handoff writer finish and retry the original Git operation; obtain a fresh audit because the earlier PASS was consumed.' \
          'Both a fresh bound dossier and its command handoff can be consumed safely.'
      fi
      cleanup_handoff_selection
    fi
  fi
  rm -f "$audit_selection"
  break
  done

  # Surface without touching the permission decision. Deliberately NOT
  # permissionDecision:"allow", which would auto-approve a command the user might
  # otherwise be asked about.
  if [[ -n "$forced_continuation" ]]; then
    additional_context="$forced_continuation"
    additional_context_bytes="$(LC_ALL=C printf '%s' "$additional_context" | wc -c | tr -d ' ')"
    (( additional_context_bytes <= deny_max_bytes )) \
      || additional_context="UNRESOLVED: ${kind} proceeds; its open high findings are in $(audit_ledger_path "$project_dir")."
    jq -nc --arg c "$additional_context" '{hookSpecificOutput:{hookEventName:"PreToolUse",additionalContext:$c}}'
  elif [[ -n "$advisories" ]]; then
    additional_context="Audit PASSED with advisories (non-blocking, no re-audit needed):
${advisories}"
    additional_context_bytes="$(LC_ALL=C printf '%s' "$additional_context" | wc -c | tr -d ' ')"
    if (( additional_context_bytes > deny_max_bytes )); then
      additional_context="Audit PASSED with advisories, but their details exceeded the 8192-byte safety limit and were omitted. They remain non-blocking; no re-audit needed."
    fi
    jq -nc --arg c "$additional_context" '{
      hookSpecificOutput: {
        hookEventName: "PreToolUse",
        additionalContext: $c
      }
    }'
  fi

}

# A `.claude/.last-audit*.json` file blocks agent commits and pushes until removed,
# so a stale copy can never pass for current audit state.
stale_approvals=()
for stale_approval in "$project_dir/.claude/.last-audit.json" \
    "$project_dir/.claude/.last-audit-handoff.json"; do
  [[ -e "$stale_approval" || -L "$stale_approval" ]] && stale_approvals+=("$stale_approval")
done
if (( ${#stale_approvals[@]} > 0 )); then
  printf -v stale_remove ' %q' "${stale_approvals[@]}"
  stale_remove="rm -f --$stale_remove"
  block_git recover "agent-tooling: remove stale .claude/.last-audit*.json: $stale_remove" \
    "Run \`$stale_remove\`, then retry the original Git operation." \
    'No .claude/.last-audit*.json file remains.'
fi

# Delegate to the git-level gate when installed: .githooks/pre-commit and pre-push
# enforce the same contract and rerun this script with GITHOOK_DELEGATED set, which
# must never defer again or both layers would stand down. Defer only when the delegate
# hook exists, because git skips a missing hook silently; when in doubt, gate here.
if [[ -z "${GITHOOK_DELEGATED:-}" ]]; then
  hooks_path="$(git config core.hooksPath 2>/dev/null || true)"
  if [[ "$hooks_path" == *".githooks" ]]; then
    [[ "$hooks_path" != /* ]] && hooks_path="$repo_root/$hooks_path"
    if [[ -x "$hooks_path/pre-$kind" ]]; then
      # A session keeps the plugin it loaded. Tooling installed mid-session moves the
      # git hooks ahead of it, and the loaded auditors then reject the newer gate's
      # audit tasks as invalid input.
      loaded_version="$(jq -r '.version // ""' "$tooling_root/plugin.json" 2>/dev/null || true)"
      adopted_version="$(jq -r '.version // ""' "${hooks_path%/.githooks}/plugin.json" \
        2>/dev/null || true)"
      if [[ -n "$loaded_version" && -n "$adopted_version" \
            && "$loaded_version" != "$adopted_version" ]]; then
        block_git recover "This session loaded agent-tooling $loaded_version, but this repository's git hooks run $adopted_version." \
          'Run /reload-plugins in Claude Code; if the host cannot reload, wait for a new session with the repository version and retry there.' \
          'Loaded and adopted plugin versions match.'
      fi
      if [[ "$match" == *:origin \
            || ( -z "${CLAUDECODE:-}" && -z "${CODEX_SANDBOX:-}" && -z "${AGENT_GATED:-}" ) ]]; then
        # The manifest retains its shell with `; exit $?`. Without that launcher,
        # a final-command exec would make the grandparent a possible human shell.
        if [[ "$#" != 2 || "${1:-}" != --launcher-pid || "${2:-}" != "$PPID" ]]; then
          block_git recover 'Agent origin requires the current retained-launcher hook wiring.' \
            'Reload the plugin or update custom PreToolUse wiring to pass --launcher-pid "$$" and end with ; exit $?.' \
            'The retained launcher is the live parent of this hook.'
        fi
        handoff_owner_pid="$(ps -p "$PPID" -o ppid= 2>/dev/null)" \
          || block_git recover 'Cannot determine agent origin; Git delegation remains blocked.' \
            'Restart the installed host launcher, verify its parent PID with ps, and retry through that live host.' 'The retained launcher identifies a live parent process.'
        handoff_owner_pid="${handoff_owner_pid//[[:space:]]/}"
        [[ "$handoff_owner_pid" =~ ^[1-9][0-9]*$ && "$handoff_owner_pid" != 1 ]] \
          || block_git recover 'Cannot determine agent origin; Git delegation remains blocked.' \
            'Restart the installed host launcher and retry through its retained PreToolUse hook.' 'The parent PID is valid and is not the init process.'
        handoff_owner_start_token="$(verdict_audit_process_start_token "$handoff_owner_pid")" \
          || block_git recover 'Cannot bind agent origin to a live process; Git delegation remains blocked.' \
            'Restart the installed host launcher and recheck its process start token before retrying.' 'The same live parent PID has a verifiable start token.'
        [[ -r "$lib_dir/git-agent-origin.sh" && -r "$hooks_path/../.agents/lib/git-agent-origin.sh" ]] \
          || block_git recover 'Installed Git hooks cannot preserve agent origin.' \
            'Update the repository tooling and reload the plugin before retrying.' 'Both installed git-agent-origin.sh libraries are readable and versions match.'
        # This library is required only when Git needs process-based origin.
        # shellcheck source=../lib/git-agent-origin.sh
        source "$lib_dir/git-agent-origin.sh" || library_failure "$lib_dir/git-agent-origin.sh"
        git_agent_origin_record "$repo_root" "$handoff_owner_pid" "$handoff_owner_start_token" \
          || block_git recover 'Cannot record agent origin; Git delegation remains blocked.' \
            'Repair access to the origin state reported by git-agent-origin.sh, then retry through the live retained launcher.' 'The origin writer persists the current PID and start token.'
      fi
      # No validation here: the git-level gate runs this same script with
      # GITHOOK_DELEGATED set, and that pass is the single consumer of the artifact.
      while ! write_command_handoff; do
        if retry_local_recovery; then continue; fi
        block_git wait "Cannot persist the command handoff at $handoff_file after one retry." \
          'Preserve the existing handoff; repair the named state path or finish its overlapping writer, then retry through the same live host.' \
          'The original command and live process identity can be written atomically.'
      done
      exit 0
    fi
  fi
fi

compatibility_checker="$tooling_root/scripts/api-compatibility.sh"
compatibility_base=''
resolve_compatibility_base() {
  if [[ "$kind" == push ]]; then
    [[ "$push_diff_hash_from_command" =~ ^[a-f0-9]{64}$ ]] || return 0
    local diff_path
    diff_path="$(git -C "$repo_root" rev-parse --path-format=absolute --git-path codex-audit/last-push-audit-context.diff)" || return 1
    bash "$compatibility_checker" audit-push-base "$repo_root" "$head" "$diff_path" "$push_diff_hash_from_command"
  else
    bash "$compatibility_checker" audit-base "$repo_root" commit "$head"
  fi
}
if [[ "$head" != '?' ]] && ! compatibility_base="$(resolve_compatibility_base)"; then
  block_git recover 'Cannot bind the OpenAPI comparison base.' \
    'Repair the local comparison snapshots, then retry the original Git operation.' \
    'The audit and compatibility check read the same base commit.'
fi
if [[ "$kind" == commit || -n "$compatibility_base" ]] \
   && ! compatibility_error="$(bash "$compatibility_checker" "$kind" "$repo_root" "$compatibility_base" 2>&1)"; then
  block_git recover "$compatibility_error" \
    "Apply the checker-specific fix above, then rerun scripts/api-compatibility.sh $kind for this repository before retrying Git." \
    'The same compatibility check passes; an audit cannot bypass it.'
fi

# Measured limits fail here in seconds; without this an auditor spends a round on them.
writing_status=0
writing_error="$(bash "$tooling_root/scripts/writing-structure.sh" "$kind" "$repo_root" 2>&1)" || writing_status=$?
if (( writing_status != 0 )); then
  # Five bounded lines keep the reason under the deny cap however many blocks a commit adds.
  writing_total="$(grep -c '' <<<"$writing_error")"
  writing_listing="$(head -n 5 <<<"$writing_error" | cut -c1-300)"
  (( writing_total <= 5 )) || writing_listing+=$'\n'"... and $(( writing_total - 5 )) more line(s)"
  if (( writing_status == 1 )); then
    block_git recover "Staged Markdown adds prose-structure violations:
$writing_listing" \
      'Apply boxlite-writing to each listed block, restage it, then rerun scripts/writing-structure.sh commit for this repository before retrying Git.' \
      'The same structure check passes; an audit cannot bypass it.'
  fi
  block_git recover "The staged-Markdown structure check could not run:
$writing_listing" \
    'Repair the named file or dependency, then rerun scripts/writing-structure.sh commit for this repository before retrying Git.' \
    'The structure check exits 0; an audit cannot bypass it.'
fi

# Installation/guidance/framework checks remain owned by the git hooks above this
# delegated call. This branch skips only the auditor verdict and deliberately returns
# context (not permissionDecision:"allow"), so host approval policy is unchanged.
if [[ "$override_active" == true ]]; then
  allow_override
fi
gate_checkpoint

# A push audit can only be produced HERE. validate_audit refuses any push dossier not
# bound to pushed_diff_sha256, and that hash comes from the ref-update stdin git hands
# the pre-push hook — input that exists for the duration of this call and cannot be
# reconstructed on a retry. Denying and asking the agent to audit afterwards would ask
# it to bind to data that no longer exists, so the producer runs at the one moment the
# exact ref update is known.
if [[ -n "${CODEX_SANDBOX:-}" && -n "${GITHOOK_DELEGATED:-}" && "$kind" == "push" ]]; then
  require_idle_worker
  headless_auditor="$tooling_root/.agents/hooks/audit/run-commit-push-audit.sh"
  if [[ -r "$headless_auditor" ]]; then
    AUDITOR_SESSION_SCOPE="$hook_session_scope" \
      AUDITOR_PROMPT_EPOCH="$hook_prompt_epoch" \
      AUDITOR_PARENT_SESSION_ID="$parent_session_id" \
      AUDITOR_PARENT_HOST="$(hook_host_kind)" AUDIT_REFEREE_ROUTE='' \
      bash "$headless_auditor" "$kind" "$command" >/dev/null 2>&1 || true
  fi
fi

# Verdict is PASS, recent, and matches current state — let the git command run.
# Consume the audit file so the next commit/push always re-audits, even if HEAD
# hasn't changed (e.g., user re-stages different content before the next commit).
if [[ -n "${GITHOOK_KEEP_AUDIT:-}" ]]; then
  validate_audit keep
else
  validate_audit consume
fi
exit 0
