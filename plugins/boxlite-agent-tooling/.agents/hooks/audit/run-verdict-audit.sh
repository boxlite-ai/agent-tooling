#!/usr/bin/env bash
# Harness-neutral verdict-audit runner: any coding agent that can run bash gets an
# INDEPENDENT auditor — the same cold-reader judgment Claude Code gets from its
# verdict-auditor subagent — instead of degrading to self-audit.
#
#   bash .agents/hooks/audit/run-verdict-audit.sh <bookkeeping_path|-> <session_id> <generation> [session_scope [native_retry_attempt]]
#
# Feeds boxlite-verdict-audit with the thin verdict-auditor launch adapter
# as the system prompt to a model CLI with Read/Bash/Write tools, which audits the
# transcript's final turn (all assistant text since the last real user message,
# mid-turn claims included) against the working tree and writes the
# requested session-scoped dossier under .agents/state/. Succeeds only if it lands.
# The source argument supplies bounded history only; the auditor discovers its own
# transcript from parent context. Use - without a source, or with a native retry
# attempt to supply the verified snapshot on stdin.
#
# Model resolution (same seam pattern as the triage classifier):
#   1. VERDICT_AUDITOR_CMD — full override; invoked with the audit prompt on stdin;
#      must leave a dossier behind. Per-harness config, tests stub it.
#   2. Current host's CLI, identified by the shared hook_host_kind accessor.
#      Unknown shell callers retain Claude-then-Codex executable discovery.
#      A known host never falls through to the other provider.
#      Claude — headless stream-json with the auditor spec as system prompt, tools
#      whitelisted, hooks disabled (no nested gates). At the configured deadline,
#      subagent_timed_drive asks for the dossier; it stops the CLI 60 s later.
#      Codex — read-only, hooks disabled, ephemeral, bounded record window. Codex writes
#      only its final response through the host-owned --output-last-message channel;
#      the parent runner validates and publishes those bytes.
#   3. No matching CLI → exit 2 with instructions (the caller sees why).
#   Every route takes its model and effort from .agents/auditor-models.tsv.
#
# Exit codes: 0 dossier written · 1 audit ran but no dossier · 2 no runner available ·
#             130 canceled by a newer user prompt/INT · 143 canceled by TERM.
set -uo pipefail

bookkeeping_source="${1:-}"
if [[ -z "$bookkeeping_source" || -z "${2:-}" || -z "${3:-}" ]]; then
  echo "usage: run-verdict-audit.sh <bookkeeping_path|-> <session_id> <generation> [session_scope [native_retry_attempt]]" >&2
  exit 2
fi
session_id="${2:-}"
audit_generation="${3:-}"
provided_session_scope="${4:-}"
native_retry_attempt="${5:-}"
audit_started_at="$(date +%s)"

project_dir="${CLAUDE_PROJECT_DIR:-$PWD}"
repo_root="$(git -C "$project_dir" rev-parse --show-toplevel 2>/dev/null \
  || ( cd "$project_dir" 2>/dev/null && pwd -P ) \
  || pwd -P)"
project_dir="$(cd "$repo_root" && pwd -P)"
tooling_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
spec_file="$tooling_root/.claude/agents/verdict-auditor.md"
audit_timeout_seconds="${VERDICT_AUDITOR_TIMEOUT:-180}"
audit_pgid=0
audit_group_identity_owned=false
audit_group_event_monitor_pid=0
audit_group_event_write_open=false
# True only when the runner's own deadline ended the audit and teardown was verified.
audit_supervisor_expired=false
request_monitor_pid=0
audit_started=false
audit_launching=false
pending_cancel_code=""
pending_cancel_reason=""
pending_cancel_tombstone=false
audit_request_body=""
audit_token="$$-$(date +%s)-${RANDOM:-0}"
owns_audit_lock=false
audit_lease_pid=0
audit_lease_event_monitor_pid=0
audit_lease_control_open=false
quarantine_counter=0
audit_verified_file=""
audit_verified_identity=""
audit_success_pending=false
history_snapshot_dir=""
history_snapshot_path=""
transcript_turn_max_bytes=262144
previous_dossier_max_bytes=65536
previous_dossier_input_path=""
previous_dossier_snapshot_path=""
retry_dossier_identity=""
retry_dossier_json=""
reflection_context=""
reflection_pending=false
history_path=""
audit_route=setup
audit_process_status=null
audit_stderr_dir=""
audit_stderr_file=""
audit_stderr_pid=0

audit_state_lib="$tooling_root/.agents/lib/verdict-audit-state.sh"
if [[ ! -r "$audit_state_lib" ]]; then
  printf 'run-verdict-audit.sh: missing %s — cannot scope the audit owner.\n' \
    "$audit_state_lib" >&2
  exit 2
fi
# shellcheck source=../../lib/verdict-audit-state.sh
source "$audit_state_lib"
# shellcheck source=../../lib/audit-request.sh
source "$tooling_root/.agents/lib/audit-request.sh" || exit 2
# shellcheck source=../../lib/audit-network.sh
source "$tooling_root/.agents/lib/audit-network.sh" || exit 2
audit_network_load || exit 2
# shellcheck source=../../lib/audit-diagnostics.sh
source "$tooling_root/.agents/lib/audit-diagnostics.sh" || exit 2
# shellcheck source=../../lib/audit-process-group.sh
source "$tooling_root/.agents/lib/audit-process-group.sh" || exit 2
# shellcheck source=../../lib/audit-reflection.sh
source "$tooling_root/.agents/lib/audit-reflection.sh"
# shellcheck source=../../lib/audit-reflection-gate.sh
source "$tooling_root/.agents/lib/audit-reflection-gate.sh"
# The prompt is a document, not a string literal: .agents/prompts/audit/verdict-runner.md.
# Loaded through the shared library so this runner and the Stop gate that offers the
# in-agent route cannot drift apart on what "proven" means.
#
# The document is the only copy. A second one drifting out of date would not announce
# itself — the audit would run and return a confident verdict against a superseded
# standard of proof. A missing document is therefore exit 2, the code this script
# already uses for "no runner available", rather than something to improvise around.
# The prompts ship in this same pinned tree, so their absence means the gates that
# reach this script are equally broken.
subagent_lib="$tooling_root/.agents/lib/subagent.sh"
if [[ ! -r "$subagent_lib" ]]; then
  printf 'run-verdict-audit.sh: missing %s — cannot build the audit prompt.\n' "$subagent_lib" >&2
  exit 2
fi
# shellcheck source=../../lib/subagent.sh
source "$subagent_lib"
# shellcheck source=../../lib/codex-cli.sh
source "$tooling_root/.agents/lib/codex-cli.sh" || exit 2
# shellcheck disable=SC2154 # Assigned by verdict-audit-state.sh above.
max_audit_timeout_seconds="$(( verdict_audit_lock_max_seconds - verdict_audit_deadline_slack_seconds ))"
audit_timeout_seconds="$(subagent_timed_timeout VERDICT_AUDITOR_TIMEOUT \
  "$audit_timeout_seconds" "$max_audit_timeout_seconds")" || exit 2
audit_host="$(hook_host_kind)" || {
  printf 'run-verdict-audit.sh: shared host detector is unavailable.\n' >&2
  exit 2
}
# Every route gets a bounded record window. Claude also receives a live record message;
# Codex and overrides receive the investigation deadline in their launch prompt.
audit_runner=none
audit_stop_seconds="$(subagent_timed_stop_seconds "$audit_timeout_seconds" "$max_audit_timeout_seconds")" || exit 2
# The completion monitor enforces audit_stop_seconds. Worker alarms fire 15 s later and
# matter only if the monitor has failed; the 60 s deadline slack covers them.
audit_backstop_seconds="$(( audit_stop_seconds + 15 ))"
if [[ -n "${VERDICT_AUDITOR_CMD:-}" ]]; then
  audit_runner=override
elif [[ "$audit_host" != codex ]] && command -v claude >/dev/null 2>&1 && [[ -r "$spec_file" ]]; then
  audit_runner=claude
elif [[ "$audit_host" != claude ]] && codex_bin="$(codex_cli_find)" && [[ -r "$spec_file" ]]; then
  audit_runner=codex
fi
# Model and effort come from the shared table (design #474). VERDICT_AUDITOR_MODEL
# remains an explicit Claude Code override, recorded as such in diagnostics.
# shellcheck source=../../lib/auditor-model.sh
source "$tooling_root/.agents/lib/auditor-model.sh" || exit 2
auditor_settings_host=claude
if [[ "$audit_runner" == codex || ( "$audit_runner" == override && "$audit_host" == codex ) ]]; then
  auditor_settings_host=codex
fi
auditor_model_load "$tooling_root" verdict-auditor "$auditor_settings_host" || exit 2
auditor_model_source=table
if [[ "$auditor_settings_host" == claude && -n "${VERDICT_AUDITOR_MODEL:-}" ]]; then
  auditor_model="$VERDICT_AUDITOR_MODEL"
  auditor_model_source=override
fi
# Print mode cannot report its effort, so a pinned effort runs without the user's
# CLAUDE_CODE_EFFORT_LEVEL, which would otherwise win; diagnostics name what was dropped.
auditor_dropped_effort=""
if [[ "$audit_runner" == claude && "$auditor_effort" != unset ]]; then
  auditor_dropped_effort="${CLAUDE_CODE_EFFORT_LEVEL:-}"
fi
auditor_observed=unobserved
if [[ -n "$provided_session_scope" ]]; then
  if [[ ! "$provided_session_scope" =~ ^git-[0-9a-f]{40}([0-9a-f]{24})?$ ]]; then
    printf 'run-verdict-audit.sh: invalid session scope.\n' >&2
    exit 2
  fi
  session_scope="$provided_session_scope"
else
  if ! session_scope="$(verdict_audit_scope_identity "$session_id" "$project_dir")"; then
    printf 'run-verdict-audit.sh: could not derive the session audit scope.\n' >&2
    exit 2
  fi
fi
if [[ ! "$audit_generation" =~ ^[1-9][0-9]*-[0-9]+-[0-9]+$ ]]; then
  printf 'run-verdict-audit.sh: the audit requires a valid generation.\n' >&2
  exit 2
fi
state_dir="$project_dir/.agents/state"
verdict_file="$(verdict_audit_state_path "$state_dir/last-verdict.json" "$session_scope")"
previous_verdict_file="$(verdict_audit_state_path "$state_dir/last-verdict.prev.json" "$session_scope")"
audit_lock_file="$(verdict_audit_state_path "$state_dir/verdict-audit.lock" "$session_scope")"
audit_mutex_file="${audit_lock_file}.mutex"
audit_request_file="$(verdict_audit_state_path "$state_dir/verdict-request" "$session_scope")"
audit_publish_mutex_file="${audit_request_file}.publish.mutex"
prompt_epoch_file="$(verdict_audit_state_path "$state_dir/verdict-prompt-epoch" "$session_scope")"
auditor_control="$tooling_root/.agents/hooks/auditor-control.sh"
auditor_control_started=false
audit_cancellation_file="$(verdict_audit_cancellation_path \
  "$state_dir" "$session_scope" "$audit_generation")"
# Audits write to a runner-owned generation file first. Promotion happens only after the
# entire process group is quiescent.
audit_output_file="${verdict_file}.audit-${audit_token}"
auditor_model_file="${audit_output_file}.model"
# shellcheck disable=SC2154 # Assigned by verdict-audit-state.sh above.
audit_deadline="$(( $(date +%s) + audit_stop_seconds + verdict_audit_deadline_slack_seconds ))"
runner_start_token="$(verdict_audit_process_start_token "$$" 2>/dev/null)" || {
  printf 'run-verdict-audit.sh: could not identify the runner process start time.\n' >&2
  exit 2
}

# Announce "an audit is running" to preflight-verdict-check.sh, which otherwise re-blocks
# the agent every few seconds for this script's whole runtime. A direct Perl child safely
# opens and flocks both stable, never-unlinked mutex files for the runner lifetime.
# Parent and holder communicate over two FIFOs created in a private directory and unlinked
# immediately after opening. The resulting descriptors cannot be replaced through the
# workspace: closing the control writer is the only clean-release protocol, and an event
# EOF without `clean` is an unambiguous lost lease. Parent death closes control even on
# SIGKILL. The adjacent metadata is: runner PID, deadline, process-group placeholder (the
# runner owns that detail), session, owner token, audit generation, and process-start token.
# Splitting exclusion from observation removes stale check/delete races and the start token
# distinguishes a crashed runner from PID reuse.
start_audit_lease_holder() {
  local channel_dir control_fifo event_fifo status=""
  channel_dir="$(mktemp -d "${TMPDIR:-/tmp}/boxlite-verdict-lease.XXXXXX" 2>/dev/null)" \
    || return 2
  chmod 700 "$channel_dir" 2>/dev/null || { rmdir "$channel_dir" 2>/dev/null; return 2; }
  control_fifo="$channel_dir/control"
  event_fifo="$channel_dir/event"
  if ! mkfifo "$control_fifo" "$event_fifo" 2>/dev/null; then
    rm -f "$control_fifo" "$event_fifo" 2>/dev/null || true
    rmdir "$channel_dir" 2>/dev/null || true
    return 2
  fi
  # Bootstrap both directions O_RDWR so no pathname open can deadlock. Holder and parent
  # then take their one-way endpoints and close the bootstraps before names are unlinked.
  if ! exec 5<>"$control_fifo" || ! exec 6<>"$event_fifo"; then
    exec 5>&- || true
    exec 6>&- || true
    rm -f "$control_fifo" "$event_fifo" 2>/dev/null || true
    rmdir "$channel_dir" 2>/dev/null || true
    return 2
  fi
  perl -MFcntl=:DEFAULT,:flock -MErrno=EAGAIN,EWOULDBLOCK,EINTR -e '
    my ($audit_path, $publish_path, $parent) = @ARGV;
    $| = 1;

    sub report {
      my ($value) = @_;
      print STDOUT $value, "\n" or exit 2;
    }

    sub open_mutex {
      my ($path) = @_;
      return if lstat($path) && -l _;
      my $flags = O_RDWR | O_CREAT | O_APPEND | O_NONBLOCK;
      $flags |= Fcntl::O_NOFOLLOW() if defined &Fcntl::O_NOFOLLOW;
      sysopen(my $fh, $path, $flags, 0600) or return;
      my @opened = stat($fh);
      my @named = lstat($path);
      return unless @opened && @named && -f $fh && $opened[3] == 1
        && $opened[0] == $named[0] && $opened[1] == $named[1];
      return $fh;
    }

    $SIG{PIPE} = "IGNORE";
    $SIG{ALRM} = sub { report("error"); exit 2 };
    alarm 3;
    my $audit = open_mutex($audit_path);
    if (!$audit) { report("error"); exit 2 }
    if (!flock($audit, LOCK_EX | LOCK_NB)) {
      report(($!{EAGAIN} || $!{EWOULDBLOCK}) ? "busy" : "error");
      exit 2;
    }
    my @audit_opened = stat($audit);
    my @audit_named = lstat($audit_path);
    if (!@audit_opened || !@audit_named || !-f $audit || $audit_opened[3] != 1
        || $audit_opened[0] != $audit_named[0]
        || $audit_opened[1] != $audit_named[1]) {
      report("error");
      exit 2;
    }
    my $publish = open_mutex($publish_path);
    if (!$publish) { report("error"); exit 2 }
    if (!flock($publish, LOCK_EX | LOCK_NB)) {
      report(($!{EAGAIN} || $!{EWOULDBLOCK}) ? "busy" : "error");
      exit 2;
    }
    my @publish_opened = stat($publish);
    my @publish_named = lstat($publish_path);
    if (!@publish_opened || !@publish_named || !-f $publish
        || $publish_opened[3] != 1
        || $publish_opened[0] != $publish_named[0]
        || $publish_opened[1] != $publish_named[1]) {
      report("error");
      exit 2;
    }
    # Ordinary termination exits without `clean`; the event monitor treats that EOF as
    # lease loss. Only control-channel EOF is a deliberate parent release.
    $SIG{TERM} = sub { exit 143 };
    $SIG{INT} = sub { exit 130 };
    $SIG{HUP} = sub { exit 129 };
    alarm 0;
    report("ok");
    my $byte = "";
    while (1) {
      my $count = sysread(STDIN, $byte, 1);
      next if !defined($count) && $!{EINTR};
      exit 2 unless defined $count;
      last if $count == 0;
    }
    report("clean");
    exit 0;
  ' "$audit_mutex_file" "$audit_publish_mutex_file" "$$" \
    <"$control_fifo" >"$event_fifo" 5>&- 6>&- 7>&- 8>&- 9>&- &
  audit_lease_pid=$!
  if ! exec 7>"$control_fifo" || ! exec 8<"$event_fifo"; then
    exec 5>&- 6>&- 7>&- 8>&- || true
    wait "$audit_lease_pid" 2>/dev/null || true
    rm -f "$control_fifo" "$event_fifo" 2>/dev/null || true
    rmdir "$channel_dir" 2>/dev/null || true
    audit_lease_pid=0
    return 2
  fi
  audit_lease_control_open=true
  exec 5>&- 6>&-
  rm -f "$control_fifo" "$event_fifo" 2>/dev/null || true
  rmdir "$channel_dir" 2>/dev/null || true
  IFS= read -r -t 3 -u 8 status || status=""
  case "$status" in
    ok)
      # This direct child is the sole event reader after the startup record. A clean
      # release consumes `clean`; malformed input or EOF signals only its actual parent.
      perl -e '
        my $parent = shift;
        while (my $line = <STDIN>) {
          exit 0 if $line eq "clean\n";
          last;
        }
        kill "USR2", $parent if getppid() == $parent;
        exit 1;
      ' "$$" <&8 7>&- 8<&- 9>&- &
      audit_lease_event_monitor_pid=$!
      exec 8<&-
      return 0
      ;;
    busy)
      stop_audit_lease_holder
      return 1
      ;;
    *)
      stop_audit_lease_holder
      return 2
      ;;
  esac
}

stop_audit_lease_holder() {
  local holder_status=0 monitor_status=0
  if [[ "$audit_lease_control_open" == true ]]; then
    exec 7>&-
    audit_lease_control_open=false
  fi
  if [[ "$audit_lease_pid" =~ ^[1-9][0-9]*$ ]]; then
    wait "$audit_lease_pid" 2>/dev/null || holder_status=$?
  fi
  audit_lease_pid=0
  if [[ "$audit_lease_event_monitor_pid" =~ ^[1-9][0-9]*$ ]]; then
    wait "$audit_lease_event_monitor_pid" 2>/dev/null || monitor_status=$?
  fi
  audit_lease_event_monitor_pid=0
  (( holder_status == 0 && monitor_status == 0 ))
}

persisted_runner_is_current() {  # pid start-token generation
  local pid="$1" expected_start="$2" expected_generation="$3"
  local actual_start command_line
  actual_start="$(verdict_audit_process_start_token "$pid" 2>/dev/null)" || return 2
  [[ "$actual_start" == "$expected_start" ]] || return 1
  command_line="$(ps -ww -p "$pid" -o command= 2>/dev/null)" || return 2
  [[ -n "$command_line" ]] || return 2
  [[ "$command_line" == *run-verdict-audit.sh* \
     && "$command_line" == *"$expected_generation"* ]] || return 1
  return 0
}

acquire_audit_lock() {
  local status existing_body existing_pid existing_start existing_extra identity_status
  command -v perl >/dev/null 2>&1 || {
    printf 'run-verdict-audit.sh: perl is required for exclusive audit ownership.\n' >&2
    return 2
  }
  mkdir -p "$(dirname "$audit_lock_file")" 2>/dev/null || return 2
  start_audit_lease_holder
  status=$?
  if (( status != 0 )); then
    return "$status"
  fi
  if ! kill -0 "$audit_lease_pid" 2>/dev/null; then
    request_cancel 143 "the audit ownership lease was lost" true
  fi
  # If a holder crashes, its immutable metadata remains until that live runner cancels.
  # Refuse a contender during this fail-closed handoff window even though the kernel lease
  # has already released; once cleanup removes metadata, the generation tombstone prevents
  # the same canceled request from restarting.
  existing_body="$(verdict_audit_read_single_record "$audit_lock_file" 2>/dev/null)" \
    || existing_body=""
  read -r existing_pid _ _ _ _ _ existing_start existing_extra <<< "$existing_body"
  if [[ "$existing_pid" =~ ^[1-9][0-9]*$ && "$existing_pid" != "$$" ]] \
    && kill -0 "$existing_pid" 2>/dev/null; then
    if [[ "$existing_start" =~ ^cksum-[0-9]+-[0-9]+$ && -z "$existing_extra" ]]; then
      persisted_runner_is_current \
        "$existing_pid" "$existing_start" "$audit_generation"
      identity_status=$?
      case "$identity_status" in
        0)
          stop_audit_lease_holder
          return 1
          ;;
        1) ;;
        *)
          stop_audit_lease_holder
          return 2
          ;;
      esac
    else
      # Malformed metadata from a live PID cannot prove the lease is stale: refuse.
      stop_audit_lease_holder
      return 1
    fi
  fi
  if ! printf '%s %s 0 %s %s %s %s\n' \
      "$$" "$audit_deadline" "$session_scope" "$audit_token" "$audit_generation" \
      "$runner_start_token" \
      | verdict_audit_write_atomic "$audit_lock_file" 2>/dev/null; then
    stop_audit_lease_holder
    return 2
  fi
  owns_audit_lock=true
  return 0
}

stop_request_monitor() {
  if [[ "$request_monitor_pid" =~ ^[1-9][0-9]*$ ]]; then
    kill -TERM "$request_monitor_pid" 2>/dev/null || true
    wait "$request_monitor_pid" 2>/dev/null || true
    request_monitor_pid=0
  fi
}

close_auditor_control() {
  [[ "$auditor_control_started" == true ]] || return 0
  auditor_control_started=false
  CLAUDE_PROJECT_DIR="$project_dir" bash "$auditor_control" external-stop \
    verdict-auditor "$audit_generation" "$session_scope" "$1" >/dev/null 2>&1
}

# Called indirectly by the EXIT trap installed in take_audit_lock().
# shellcheck disable=SC2329
cleanup_audit_lock() {
  local original_status=$? body owner_pid owner_token extra _ lease_status=0
  local control_cleanup_failed=false timeout_recorded=false
  if [[ "$reflection_pending" == true ]]; then
    local reflection_terminal=error
    (( original_status == 130 || original_status == 143 )) && reflection_terminal=cancel
    audit_reflection_gate "$reflection_context" "$reflection_terminal" "$audit_token" \
      "$(jq -nc --arg route "$audit_route" --argjson status "$original_status" \
        --argjson process "$audit_process_status" --argjson elapsed "$(( $(date +%s) - audit_started_at ))" \
        '{route:$route,runner_exit:$status,process_exit:$process,elapsed_seconds:$elapsed}')" >/dev/null \
      && timeout_recorded=true
  fi
  # Stop releases a turn on 124 only for an attempt the history holds as ERROR.
  if (( original_status == 124 )) && [[ "$timeout_recorded" != true ]]; then
    printf 'run-verdict-audit.sh: could not record the expired audit in its history.\n' >&2
    original_status=1
  fi
  if [[ -n "$history_snapshot_path" ]]; then
    rm -f "$history_snapshot_path" 2>/dev/null || true
    history_snapshot_path=""
  fi
  if [[ -n "$history_snapshot_dir" ]]; then
    rmdir "$history_snapshot_dir" 2>/dev/null || true
    history_snapshot_dir=""
  fi
  if [[ -n "$previous_dossier_snapshot_path" ]]; then
    rm -f "$previous_dossier_snapshot_path" 2>/dev/null || true
    previous_dossier_snapshot_path=""
  fi
  local control_terminal="${audit_verdict:-unavailable}"
  (( original_status == 0 )) || control_terminal=unavailable
  close_auditor_control "$control_terminal" || control_cleanup_failed=true
  # A successful audit is not committed until the holder's clean-release handshake.
  # Keep request revocation observable through that wait; non-success exits do not
  # need the monitor and tear it down immediately.
  (( original_status == 0 )) || stop_request_monitor
  if [[ "$owns_audit_lock" == true ]]; then
    :
  else
    if [[ "$control_cleanup_failed" == true ]]; then
      remove_verified_publication
      rm -f "$audit_output_file" 2>/dev/null || true
      remove_owned_verdict
      [[ -n "$retry_dossier_identity" ]] || retire_matching_session_verdict
      printf 'run-verdict-audit.sh: could not close auditor prompt state.\n' >&2
      trap - EXIT
      finish_audit_diagnostic 2
      exit 2
    fi
    finish_audit_diagnostic "$original_status"
    # An unrecorded expiry above set 1; the trap must exit with it, not keep 124.
    (( original_status != 1 )) || { trap - EXIT; exit 1; }
    return 0
  fi
  if body="$(verdict_audit_read_single_record "$audit_lock_file" 2>/dev/null)"; then
    read -r owner_pid _ _ _ owner_token _ _ extra <<< "$body"
    if [[ "$owner_pid" == "$$" && "$owner_token" == "$audit_token" && -z "$extra" ]]; then
      rm -f "$audit_lock_file"
    fi
  fi
  stop_audit_lease_holder || lease_status=$?
  owns_audit_lock=false
  if (( original_status == 124 && lease_status != 0 )); then
    printf 'run-verdict-audit.sh: the audit lease was lost before its deadline was reported.\n' >&2
    original_status=1
  fi
  if (( original_status == 0 && lease_status != 0 )); then
    stop_request_monitor
    if ! revoke_canceled_generation_authority; then
      printf 'run-verdict-audit.sh: could not durably revoke generation %s after lease loss\n' \
        "$audit_generation" >&2
    fi
    remove_verified_publication
    rm -f "$audit_output_file" 2>/dev/null || true
    remove_owned_verdict
    retire_matching_session_verdict
    printf 'run-verdict-audit.sh: cancelled — the audit ownership lease was lost before success\n' \
      >&2
    trap - EXIT
    finish_audit_diagnostic 143
    exit 143
  fi
  if [[ "$control_cleanup_failed" == true ]]; then
    stop_request_monitor
    remove_verified_publication
    rm -f "$audit_output_file" 2>/dev/null || true
    remove_owned_verdict
    [[ -n "$retry_dossier_identity" ]] || retire_matching_session_verdict
    printf 'run-verdict-audit.sh: could not close auditor prompt state.\n' >&2
    trap - EXIT
    finish_audit_diagnostic 2
    exit 2
  fi
  if (( original_status == 0 )); then
    if ! audit_request_is_current; then
      stop_request_monitor
      remove_verified_publication
      rm -f "$audit_output_file" 2>/dev/null || true
      remove_owned_verdict
      retire_matching_session_verdict
      printf 'run-verdict-audit.sh: cancelled — the audit generation was revoked before lease commit\n' \
        >&2
      trap - EXIT
      finish_audit_diagnostic 130
      exit 130
    fi
    # Publication is committed only after the holder returned `clean` and both direct
    # channel children were reaped successfully. The stable hardlink remains; drop only
    # the private ownership name now that no late lease-loss rollback is possible.
    [[ -z "$audit_verified_file" ]] || rm -f "$audit_verified_file" 2>/dev/null || true
    audit_verified_file=""
    audit_verified_identity=""
    if [[ "$audit_success_pending" == true ]]; then
      printf 'audit complete: %s → %s\n' "$audit_verdict" "$verdict_file"
    fi
    stop_request_monitor
  fi
  finish_audit_diagnostic "$original_status"
  (( original_status != 1 )) || { trap - EXIT; exit 1; }
}

# shellcheck disable=SC2329 # Called by EXIT cleanup and its failure branches.
finish_audit_diagnostic() {
  local status="$1" outcome=ERROR
  exec 4>&-
  if (( audit_stderr_pid > 0 )); then
    if [[ "${audit_group_cleanup_unverified:-false}" != true ]] ||
       : > "$audit_stderr_dir/abort"; then
      wait "$audit_stderr_pid" 2>/dev/null || true
    fi
  fi
  if (( status == 130 || status == 143 )); then outcome=CANCELED
  elif (( status == 0 )); then outcome="${audit_verdict:-ERROR}"; fi
  local auditor_settings=null resolved_model=""
  # The Claude route's driver writes the model its init event reports (design #643).
  if [[ -f "$auditor_model_file" ]]; then
    resolved_model="$(head -c 100 "$auditor_model_file" | tr -cd 'A-Za-z0-9._:/+-')"
    rm -f "$auditor_model_file"
  fi
  if [[ -n "${auditor_model:-}" ]]; then
    auditor_settings="$(audit_diagnostic_auditor "$auditor_model" "$auditor_effort" \
      "$auditor_model_source" "$auditor_observed" "$auditor_dropped_effort" "$resolved_model")" \
      || auditor_settings=null
  fi
  audit_diagnostic_record "$project_dir" "$session_scope" verdict "$audit_generation" \
    "$audit_token" "$audit_route" "$audit_started_at" "$audit_process_status" "$status" \
    "$outcome" "$audit_stderr_file" "$auditor_settings" || true
  [[ -z "$audit_stderr_file" ]] || rm -f "$audit_stderr_file"
  if [[ -n "$audit_stderr_dir" ]]; then
    rm -f "$audit_stderr_dir/abort" "$audit_stderr_dir/group-ready" "$audit_stderr_dir/group-kill"
    rmdir "$audit_stderr_dir" 2>/dev/null || true
  fi
}

# A session-scoped runner is authorized by the request the Stop gate wrote before
# emitting its command. Publishing the lock first closes the startup race: input that
# arrived earlier removes the request and is caught here; input that arrives later is
# observed by the runner's request monitor.
audit_request_is_current() {
  local body request_generation request_deadline message_id extra now
  [[ -r "$audit_request_file" ]] || return 1
  verdict_audit_cancellation_exists "$audit_cancellation_file" && return 1
  body="$(verdict_audit_read_single_record "$audit_request_file" 2>/dev/null)" || return 1
  read -r request_generation request_deadline message_id extra <<< "$body"
  now="$(date +%s)"
  verdict_audit_epoch_is_bounded "$request_deadline" || return 1
  [[ "$request_generation" == "$audit_generation" \
     && "$message_id" =~ ^cksum-[0-9]+-[0-9]+$ \
     && -z "$extra" ]] || return 1
  # shellcheck disable=SC2154 # Assigned by verdict-audit-state.sh above.
  if (( now <= request_deadline \
        && request_deadline <= now + verdict_audit_lock_max_seconds )); then
    audit_request_body="$body"
    return 0
  fi
  return 1
}

# Move a shared session dossier to a runner-unique same-directory pathname before reading
# its generation. The rename selects one inode atomically; a newer writer that appears
# afterward stays at the stable path and can never be unlinked by this cleanup. A moved
# non-owned generation is restored with link(2) no-clobber semantics. If another writer
# already occupies the stable path, preserve both files and fail closed rather than guess.
restore_quarantined_state() {  # quarantined-path stable-path
  if verdict_audit_restore_no_clobber "$1" "$2" 2>/dev/null; then
    return 0
  fi
  printf 'run-verdict-audit.sh: could not safely restore non-owned state from %s to %s\n' \
    "$1" "$2" >&2
  return 1
}

# BSD `mv file directory` changes meaning and nests the source under the destination.
# rename(2) always treats both arguments as exact pathnames, so a directory appearing in
# the promotion gap fails without moving the runner-owned stage out of cleanup reach.
rename_exact_path() {  # source destination
  verdict_audit_rename_exact "$1" "$2"
}

retire_matching_session_verdict() {
  local quarantined_verdict dossier_generation dossier_snapshot dossier_json
  quarantine_counter=$(( quarantine_counter + 1 ))
  quarantined_verdict="${verdict_file}.cancel-${audit_token}-${quarantine_counter}"
  [[ -f "$verdict_file" || -L "$verdict_file" ]] || return 0
  if ! rename_exact_path "$verdict_file" "$quarantined_verdict" 2>/dev/null; then
    return 0
  fi
  dossier_snapshot="$(verdict_audit_read_json_snapshot \
    "$quarantined_verdict" 2>/dev/null)" || dossier_snapshot=""
  dossier_json=""
  [[ "$dossier_snapshot" == *$'\n'* ]] \
    && dossier_json="${dossier_snapshot#*$'\n'}"
  dossier_generation="$(printf '%s' "$dossier_json" \
    | jq -r '.generation // ""' 2>/dev/null || echo '')"
  if [[ "$dossier_generation" == "$audit_generation" ]]; then
    rm -f "$quarantined_verdict"
    return 0
  fi
  restore_quarantined_state "$quarantined_verdict" "$verdict_file"
}

# A runner owns a matching generation only on an ordinary rejection while its exact
# request is still current.
remove_owned_verdict() {  # [while-current]
  # A failed replacement owns its staging file only. The earlier decision
  # shares the generation and remains authoritative until commit.
  if [[ "${1:-}" == "while-current" && -z "$retry_dossier_identity" ]] && audit_request_is_current; then
    retire_matching_session_verdict
  fi
}

# Once promotion succeeds, the selected stage inode remains the runner's ownership token
# through the final authority and lease checks. Rollback selects the stable pathname first
# and removes it only when it still names that exact inode; a concurrent replacement is
# restored untouched.
remove_verified_publication() {
  if [[ -n "$audit_verified_identity" ]]; then
    verdict_audit_unlink_if_identity \
      "$verdict_file" "$audit_verified_identity" >/dev/null 2>&1 || true
  fi
  [[ -z "$audit_verified_file" ]] || rm -f "$audit_verified_file" 2>/dev/null || true
  audit_verified_file=""
  audit_verified_identity=""
}

publish_cancellation_tombstone() {
  local fallback_file="${audit_cancellation_file}.fallback-${audit_token}"
  mkdir -p "$(dirname "$audit_cancellation_file")" 2>/dev/null || return 1
  # Any pre-existing entry at the canonical path is already a visible fail-closed
  # revocation, even when its unsafe type prevents writing a JSON record into it.
  verdict_audit_cancellation_exists "$audit_cancellation_file" && return 0
  if ! printf '%s\n' "$audit_request_body" \
      | verdict_audit_write_atomic "$audit_cancellation_file" 2>/dev/null; then
    printf '%s\n' "$audit_request_body" \
      | verdict_audit_write_exclusive_regular "$fallback_file" 2>/dev/null \
      || return 1
  fi
  return 0
}

revoke_canceled_generation_authority() {
  publish_cancellation_tombstone && return 0
  # When a parent directory refuses new names, removing or invalidating the exact
  # authorized request still makes the canceled generation impossible to reload.
  retire_canceled_request_authority >/dev/null 2>&1 && return 0
  if capture_matching_request_authority >/dev/null 2>&1 \
     && verdict_audit_invalidate_record_if_matches \
          "$audit_request_file" "$audit_request_body" >/dev/null 2>&1; then
    return 0
  fi
  return 1
}

capture_matching_request_authority() {
  if [[ -z "$audit_request_body" ]]; then
    local body request_generation request_deadline message_id extra
    body="$(verdict_audit_read_single_record "$audit_request_file" 2>/dev/null)" \
      || return 1
    read -r request_generation request_deadline message_id extra <<< "$body"
    verdict_audit_epoch_is_bounded "$request_deadline" || return 1
    [[ "$request_generation" == "$audit_generation" \
       && "$message_id" =~ ^cksum-[0-9]+-[0-9]+$ \
       && -z "$extra" ]] || return 1
    audit_request_body="$body"
  fi
  return 0
}

retire_canceled_request_authority() {
  capture_matching_request_authority || return 1
  verdict_audit_remove_record_if_matches \
    "$audit_request_file" "$audit_request_body" >/dev/null 2>&1
}

quiesce_audit_group() {
  local i=0 owned_pgid="$audit_pgid" cleanup_status=0
  if [[ "$owned_pgid" =~ ^[1-9][0-9]*$ \
     && "$audit_group_identity_owned" == true ]]; then
    if audit_group_uses_controller; then
      if ! audit_group_stop_controller "$audit_stderr_dir" 2 "$owned_pgid"; then
        audit_group_cleanup_unverified=true
        cleanup_status=1
        printf 'run-verdict-audit.sh: could not verify audit group cleanup.\n' >&2
      fi
    elif kill -0 "$owned_pgid" 2>/dev/null; then
      kill -TERM -- "-$owned_pgid" 2>/dev/null || true
      while (( i < 40 )) && audit_group_has_residual_members "$owned_pgid"; do
        sleep 0.05
        (( i += 1 ))
      done
      kill -KILL -- "-$owned_pgid" 2>/dev/null || true
    fi
    if (( cleanup_status == 0 )); then wait "$owned_pgid" 2>/dev/null || true; fi
  fi
  stop_audit_group_event_monitor >/dev/null 2>&1 || true
  audit_group_identity_owned=false
  audit_pgid=0
  return "$cleanup_status"
}

# Called indirectly by the signal traps installed in take_audit_lock().
# shellcheck disable=SC2329
cancel_audit() {  # exit-code reason [publish-tombstone]
  local exit_code="$1" reason="$2" publish_tombstone="${3:-false}"
  trap '' INT TERM USR1 USR2
  stop_request_monitor
  if [[ "$publish_tombstone" == true ]] \
     && ! revoke_canceled_generation_authority; then
    printf 'run-verdict-audit.sh: could not durably revoke generation %s\n' \
      "$audit_generation" >&2
  fi
  if [[ "$audit_started" == true ]]; then
    # Revoke authority before process cleanup. Even a native-style late writer cannot
    # authorize a turn once UserPromptSubmit removed its request or INT/TERM published
    # this generation's tombstone. Never remove the shared request here: a newer
    # generation may already have replaced it by the time a delayed signal is handled.
    remove_verified_publication
    rm -f "$audit_output_file"
    remove_owned_verdict
    retire_matching_session_verdict
    quiesce_audit_group
    # The child may write while handling TERM. Removal AFTER quiescence closes that race.
    remove_verified_publication
    rm -f "$audit_output_file"
    remove_owned_verdict
    retire_matching_session_verdict
  fi
  printf 'run-verdict-audit.sh: cancelled — %s\n' "$reason" >&2
  exit "$exit_code"
}

# A signal can land after the background group exists but before `$!` is published.
# Record it during that two-command launch window, then cancel once ownership is known.
# shellcheck disable=SC2329
request_cancel() {  # exit-code reason [publish-tombstone]
  if [[ "$audit_launching" == true ]]; then
    pending_cancel_code="$1"
    pending_cancel_reason="$2"
    pending_cancel_tombstone="${3:-false}"
    return 0
  fi
  cancel_audit "$1" "$2" "${3:-false}"
}

# Keep history bounded. Evidence discovery and its read boundary belong to the skill.
snapshot_history() {
  local created_snapshot_dir selected_snapshot selected_json normalized_snapshot
  local normalized_bytes
  created_snapshot_dir="$(mktemp -d \
    "${TMPDIR:-/tmp}/boxlite-verdict-history.XXXXXX" 2>/dev/null)" || return 1
  history_snapshot_dir="$created_snapshot_dir"
  chmod 700 "$history_snapshot_dir" 2>/dev/null || return 1
  history_snapshot_dir="$(cd "$history_snapshot_dir" && pwd -P)" || return 1
  history_snapshot_path="$history_snapshot_dir/history.json"
  if [[ -n "$native_retry_attempt" ]]; then
    # Stop matched this exact capture. A concurrent Stop can replace the shared file.
    [[ "$bookkeeping_source" == - && -n "$retry_dossier_json" ]] &&
      jq -e --arg id "$native_retry_attempt" '.history_review.attempt_id == $id' \
        <<<"$retry_dossier_json" >/dev/null || return 1
    normalized_snapshot="$(perl -e '
      alarm 2;
      my $max = shift;
      my $size = read(STDIN, my $body, $max + 1);
      exit 1 unless $size && $size <= $max && index($body, "\0") < 0;
      print $body;
    ' "$transcript_turn_max_bytes" | verdict_audit_normalize_turn_snapshot "$transcript_turn_max_bytes")" || return 1
    jq -e '.truncated == false and .native_range != null' <<<"$normalized_snapshot" >/dev/null || return 1
  elif [[ "$bookkeeping_source" == - ]]; then
    verdict_audit_failed_turn_snapshot "$transcript_turn_max_bytes" \
      | verdict_audit_write_exclusive_regular "$history_snapshot_path"
    return $?
  else
    selected_snapshot="$(verdict_audit_read_regular_state \
      "$bookkeeping_source" "$transcript_turn_max_bytes" json 2>/dev/null)" \
      || selected_snapshot=""
    selected_json=""
    [[ "$selected_snapshot" == *$'\n'* ]] \
      && selected_json="${selected_snapshot#*$'\n'}"
    normalized_snapshot="$(printf '%s' "$selected_json" \
      | verdict_audit_normalize_turn_snapshot \
          "$transcript_turn_max_bytes" 2>/dev/null || true)"
  fi
  if [[ -n "$normalized_snapshot" ]]; then
    normalized_bytes="$(LC_ALL=C printf '%s\n' "$normalized_snapshot" \
      | wc -c | tr -d ' ')"
    if [[ ! "$normalized_bytes" =~ ^[0-9]+$ \
       || "$normalized_bytes" -gt "$transcript_turn_max_bytes" ]] \
       || ! printf '%s\n' "$normalized_snapshot" \
            | verdict_audit_write_exclusive_regular \
                "$history_snapshot_path" 2>/dev/null; then
      return 1
    fi
  elif ! verdict_audit_snapshot_final_turn \
        "$bookkeeping_source" "$history_snapshot_path" \
        "$verdict_audit_final_turn_max_bytes" "$transcript_turn_max_bytes"; then
    printf 'run-verdict-audit.sh: transcript must be stable, regular JSONL whose final turn is at most %s bytes; auditor was not started.\n' \
      "$verdict_audit_final_turn_max_bytes" >&2
    return 1
  fi
}

snapshot_previous_dossier() {
  local previous_snapshot previous_json previous_input
  previous_dossier_snapshot_path="${previous_verdict_file}.input-${audit_token}"
  if [[ -e "$previous_verdict_file" || -L "$previous_verdict_file" ]]; then
    previous_snapshot="$(verdict_audit_read_regular_state \
      "$previous_verdict_file" "$previous_dossier_max_bytes" json 2>/dev/null)" \
      || previous_snapshot=""
    previous_json=""
    [[ "$previous_snapshot" == *$'\n'* ]] \
      && previous_json="${previous_snapshot#*$'\n'}"
    previous_json="$(printf '%s' "$previous_json" \
      | verdict_audit_normalize_dossier 2>/dev/null || true)"
    if [[ -z "$previous_json" ]]; then
      previous_input="$(verdict_audit_failed_prior_snapshot)" || return 1
    else
      previous_input="$previous_json"
    fi
  else
    previous_input="$(verdict_audit_absent_prior_snapshot)" || return 1
  fi
  if ! printf '%s\n' "$previous_input" \
      | verdict_audit_write_exclusive_regular \
          "$previous_dossier_snapshot_path" 2>/dev/null; then
    previous_dossier_snapshot_path=""
    return 1
  fi
  previous_dossier_input_path="$previous_dossier_snapshot_path"
}

# A generation identifies the request, not the file occupying its publication path.
# Capture the prior FAIL before launch; never adopt a competing result seen later.
snapshot_retry_dossier() {
  local identity snapshot normalized
  identity="$(verdict_audit_path_identity "$verdict_file" 2>/dev/null)" || return 0
  snapshot="$(verdict_audit_read_regular_state \
    "$verdict_file" "$previous_dossier_max_bytes" json "$identity" 2>/dev/null)" || return 0
  normalized="$(printf '%s' "${snapshot#*$'\n'}" \
    | verdict_audit_normalize_dossier 2>/dev/null)" || return 0
  if jq -e --arg generation "$audit_generation" \
      '.generation == $generation and .verdict == "FAIL"' <<< "$normalized" >/dev/null; then
    retry_dossier_identity="$identity"
    retry_dossier_json="$normalized"
  fi
}

retry_dossier_matches() {
  local snapshot normalized
  snapshot="$(verdict_audit_read_regular_state \
    "$1" "$previous_dossier_max_bytes" json "$retry_dossier_identity" 2>/dev/null)" \
    || return 1
  normalized="$(printf '%s' "${snapshot#*$'\n'}" \
    | verdict_audit_normalize_dossier 2>/dev/null)" || return 1
  [[ "$normalized" == "$retry_dossier_json" ]]
}

# A second exchange could displace a verdict that arrived after our checks.
# Retire only our provisional inode and never overwrite a later publication.
rollback_retry() {
  if audit_request_is_current &&
     verdict_audit_selected_identity_matches "$audit_verified_file" "$displaced_identity" &&
     verdict_audit_unlink_if_identity "$verdict_file" "$audit_verified_identity" &&
     audit_request_is_current &&
     verdict_audit_selected_identity_matches "$audit_verified_file" "$displaced_identity"; then
    verdict_audit_restore_no_clobber "$audit_verified_file" "$verdict_file" || true
  fi
}

take_audit_lock() {
  local status
  trap cleanup_audit_lock EXIT
  trap 'request_cancel 130 "a new user prompt arrived" false' USR1
  trap 'request_cancel 143 "the audit ownership lease was lost" true' USR2
  trap 'request_cancel 130 "the runner was interrupted" true' INT
  trap 'request_cancel 143 "the runner was terminated" true' TERM
  acquire_audit_lock
  status=$?
  case "$status" in
    0) ;;
    1)
      printf 'run-verdict-audit.sh: another audit already owns %s\n' "$audit_lock_file" >&2
      exit 2
      ;;
    *)
      printf 'run-verdict-audit.sh: could not acquire exclusive ownership of %s\n' \
        "$audit_lock_file" >&2
      exit 2
      ;;
  esac
}
take_audit_lock
if ! audit_request_is_current; then
  cancel_audit 130 "the audit generation was revoked before launch"
fi
snapshot_retry_dossier
if ! snapshot_history; then
  exit 2
fi
if ! snapshot_previous_dossier; then
  printf 'run-verdict-audit.sh: could not publish a bounded prior-dossier snapshot.\n' >&2
  exit 2
fi
audit_prompt_epoch="$(verdict_audit_read_single_record \
  "$prompt_epoch_file" 2>/dev/null)" || audit_prompt_epoch=""
if request_context="$(audit_request_context_read "$project_dir" "$session_scope" 2>/dev/null)"; then
  audit_prompt_epoch="$(jq -r .origin_epoch <<< "$request_context")"
  [[ "$audit_prompt_epoch" != - ]] || audit_prompt_epoch=""
fi
if [[ -n "$audit_prompt_epoch" ]]; then
  [[ -r "$auditor_control" ]] || {
    printf 'run-verdict-audit.sh: auditor lifecycle control is unavailable.\n' >&2
    exit 2
  }
  if ! CLAUDE_PROJECT_DIR="$project_dir" bash "$auditor_control" external-start \
      verdict-auditor "$audit_generation" "$session_scope" "$audit_prompt_epoch" \
      >/dev/null 2>&1; then
    printf 'run-verdict-audit.sh: could not start auditor prompt state.\n' >&2
    exit 2
  fi
  auditor_control_started=true
fi

# Frontmatter (--- ... ---) is subagent WIRING — name, tools, and now the model and
# reasoning effort the Task path launches with. None of it is instruction, so none of it
# may reach the model as part of the procedure. Named rather than inlined at the call
# site because that call site sits in the claude-CLI branch, which the suite can only
# enter by faking `claude` on PATH; as an inline awk this parse had zero coverage while
# quietly deciding what the auditor is told.
strip_frontmatter() {  # $1 = spec file
  awk 'BEGIN{fm=0} NR==1 && /^---$/{fm=1; next} fm==1 && /^---$/{fm=2; next} fm!=1' "$1"
}

# Codex's read-only sandbox deliberately cannot create the throwaway Git index used by
# the auditor procedure. Capture that one write-requiring value in the parent, before
# launch, so the auditor can keep the whole workspace read-only without guessing the
# dossier binding.
compute_audit_tree_hash() {
  audit_request_tree "$project_dir"
}

expected_branch="$(git -C "$repo_root" branch --show-current 2>/dev/null || printf '')"
expected_head="$(git -C "$repo_root" rev-parse HEAD 2>/dev/null || printf '')"
investigation_deadline="$(( $(date +%s) + audit_timeout_seconds ))"
reflection_context="$(jq -nc --arg root "$project_dir" --arg session "$session_scope" \
  --arg epoch "${audit_prompt_epoch:-0}" --arg branch "${expected_branch:-HEAD}" \
  '{repo_root:$root,session:$session,epoch:$epoch,branch:$branch,gate:"verdict"}')" || exit 2
history_tree="$(compute_audit_tree_hash)" || {
  printf 'run-verdict-audit.sh: could not capture the working-tree hash that binds the audit history.\n' >&2
  exit 2
}
history_input="$(jq -nc --arg branch "$expected_branch" --arg head "$expected_head" \
  --arg tree "$history_tree" --arg generation "$audit_generation" --argjson deadline "$investigation_deadline" \
  --slurpfile turn "$history_snapshot_path" \
  '{binding:{branch:$branch,head:$head,tree_hash:$tree,generation:$generation},
    snapshot:{transcript:$turn,tree:$tree},deadline:$deadline}')" || exit 2
history_request="$(audit_reflection_gate "$reflection_context" prepare "$audit_token" "$history_input")" || exit 2
reflection_pending=true
history_path="$(jq -r .history_path <<<"$history_request")"
task_input_json="$(jq -nc \
  --arg repo_root "$repo_root" \
  --arg parent_session_id "$session_id" \
  --arg parent_host "$audit_host" \
  --arg audit_started_at "$audit_started_at" \
  --arg dossier_path "$audit_output_file" \
  --arg previous_dossier_path "$previous_dossier_input_path" \
  --arg audit_generation "$audit_generation" \
  --arg expected_branch "$expected_branch" \
  --arg expected_head "$expected_head" \
  '{repo_root:$repo_root, parent_session_id:$parent_session_id,
    parent_host:$parent_host, audit_started_at:$audit_started_at,
    dossier_path:$dossier_path, previous_dossier_path:$previous_dossier_path,
    audit_generation:$audit_generation, expected_branch:$expected_branch,
    expected_head:$expected_head}')"
task_input_json="$(jq -c --arg history "$history_path" '. + {history_path:$history}' <<<"$task_input_json")"
if ! grep -qF 'Audit input v1 declaration.' "$tooling_root/.agents/skills/boxlite-verdict-audit/SKILL.md" \
   || ! audit_prompt="$(subagent_audit_prompt audit/verdict-runner "$tooling_root" "$task_input_json")"; then
  printf 'run-verdict-audit.sh: could not load .agents/prompts/audit/verdict-runner.md.\n' >&2
  exit 2
fi
validation_prompt="$(subagent_prompt audit/dossier-validation "$tooling_root" \
  "validator_json=$(jq -nc --arg path "$tooling_root/scripts/validate-audit-dossier.sh" '{path:$path}')")" || exit 2
audit_prompt+=$'\n\n'"$validation_prompt"
audit_prompt+=$'\nRuntime investigation deadline (Unix seconds): '"$investigation_deadline"
audit_prompt+=$'\n\n'"$(subagent_prompt audit/deadline-policy "$tooling_root")" || exit 2
reflection_prompt="$(subagent_prompt audit/audit-reflection "$tooling_root")" || exit 2
audit_prompt+=$'\nHistory schema JSON: '"$(jq -nc --arg path "$tooling_root/.agents/hooks/audit/commit-push-audit.schema.json" '{path:$path}')"
audit_prompt+=$'\n\n'"$reflection_prompt"
if [[ "$audit_runner" == claude ]]; then
  record_message="$(subagent_prompt subagent/timed-subagent "$tooling_root")" || exit 2
  record_message="$(subagent_timed_message passed "${record_message#$'\n'}")" || exit 2
fi

# Each launch clears its output path to establish freshness without second-resolution
# mtime comparisons. Each run uses a unique stage and hands off the captured prior FAIL
# only after validating the replacement. Clearing
# stays inside the selected runner branch so no-runner exits preserve existing state.
start_request_monitor() {
  local runner_pid="$$"
  # One process compares the exact authorized request without spawning cat/date/sleep on
  # every poll. getppid() binds the signal to this runner even if it is SIGKILLed and its
  # numeric PID is later reused. Mutex ownership lives in a separate parent-bound holder,
  # so neither this monitor nor the auditor can inherit and strand the lease.
  perl -MFcntl=:DEFAULT -e '
    my ($path, $expected, $parent) = @ARGV;

    sub read_record {
      my ($record_path) = @_;
      return if lstat($record_path) && -l _;
      my $flags = O_RDONLY | O_NONBLOCK;
      $flags |= Fcntl::O_NOFOLLOW() if defined &Fcntl::O_NOFOLLOW;
      sysopen(my $fh, $record_path, $flags) or return;
      my @opened = stat($fh);
      my @named = lstat($record_path);
      return unless @opened && @named && -f $fh
        && $opened[0] == $named[0] && $opened[1] == $named[1];
      my $body = "";
      while (length($body) <= 4096) {
        my $chunk = "";
        my $count = sysread($fh, $chunk, 4097 - length($body));
        return unless defined $count;
        last if $count == 0;
        $body .= $chunk;
      }
      return if length($body) > 4096;
      my @named_after = lstat($record_path);
      return unless @named_after
        && $opened[0] == $named_after[0] && $opened[1] == $named_after[1];
      return if $body =~ /[\0\r]/;
      $body =~ s/\n\z//;
      return if $body eq "" || index($body, "\n") >= 0;
      return $body;
    }

    while (getppid() == $parent) {
      my $body = read_record($path);
      if (!defined($body) || $body ne $expected) {
        kill "USR1", $parent;
        exit 0;
      }
      select(undef, undef, undef, 0.05);
    }
  ' "$audit_request_file" "$audit_request_body" "$runner_pid" 7>&- 8>&- 9>&- 13>&- 14<&- &
  request_monitor_pid=$!
}

start_audit_group_event_channel() {
  local channel_dir event_fifo monitor_timeout
  channel_dir="$(mktemp -d "${TMPDIR:-/tmp}/boxlite-verdict-group.XXXXXX" 2>/dev/null)" \
    || return 1
  chmod 700 "$channel_dir" 2>/dev/null || { rmdir "$channel_dir" 2>/dev/null; return 1; }
  event_fifo="$channel_dir/event"
  if ! mkfifo "$event_fifo" 2>/dev/null || ! exec 5<>"$event_fifo"; then
    exec 5>&- || true
    rm -f "$event_fifo" 2>/dev/null || true
    rmdir "$channel_dir" 2>/dev/null || true
    return 1
  fi
  if ! exec 8<"$event_fifo" || ! exec 9>"$event_fifo"; then
    exec 5>&- 8>&- 9>&- || true
    rm -f "$event_fifo" 2>/dev/null || true
    rmdir "$channel_dir" 2>/dev/null || true
    return 1
  fi
  exec 5>&-
  rm -f "$event_fifo" 2>/dev/null || true
  rmdir "$channel_dir" 2>/dev/null || true
  monitor_timeout="$audit_stop_seconds"
  # A direct child owns the event read. A valid `done N` record means the model command
  # returned; EOF or malformed bytes is a fail-closed completion failure. Its alarm is the
  # audit's hard deadline and exits 124; run_in_audit_group checks the clock too, so a
  # worker that writes `done 124` early is not taken for an expiry.
  perl -e '
    my $timeout = shift;
    $SIG{ALRM} = sub { exit 124 };
    alarm $timeout;
    my $line = <STDIN>;
    exit 125 unless defined($line) && $line =~ /\Adone ([0-9]{1,3})\n\z/ && $1 <= 255;
    my $status=$1;
    alarm 0;
    exit $status;
  ' "$monitor_timeout" <&8 7>&- 8<&- 9>&- &
  audit_group_event_monitor_pid=$!
  audit_group_event_write_open=true
  exec 8<&-
  return 0
}

stop_audit_group_event_monitor() {
  local monitor_status=0
  if [[ "$audit_group_event_write_open" == true ]]; then
    exec 9>&-
    audit_group_event_write_open=false
  fi
  if [[ "$audit_group_event_monitor_pid" =~ ^[1-9][0-9]*$ ]]; then
    wait "$audit_group_event_monitor_pid" 2>/dev/null || monitor_status=$?
  fi
  audit_group_event_monitor_pid=0
  return "$monitor_status"
}

publish_audit_group_completion() {  # command-status
  printf 'done %s\n' "$1" >&9
}

run_in_audit_group() {
  local command_prompt="$1" runner_pid="$$" command_status="" monitor_status=0
  local group_started_at
  local diagnostic_abort=""
  shift
  audit_stderr_dir="$(mktemp -d "${TMPDIR:-/tmp}/boxlite-audit-stderr.XXXXXX")" || return 1
  audit_stderr_file="$audit_stderr_dir/tail"
  chmod 700 "$audit_stderr_dir" || return 1
  mkfifo "$audit_stderr_dir/pipe" || return 1
  if audit_group_uses_controller; then diagnostic_abort="$audit_stderr_dir/abort"; fi
  (exec 7>&-; audit_diagnostic_tail "$diagnostic_abort" < "$audit_stderr_dir/pipe" > "$audit_stderr_file") &
  audit_stderr_pid=$!
  exec 4>"$audit_stderr_dir/pipe"
  rm -f "$audit_stderr_dir/pipe"
  # Job control gives this one background sentinel a fresh process group on Bash 3,
  # available on both macOS and Linux. The sentinel runs and reaps the model pipeline,
  # publishes completion over a parent-owned unlinked FIFO, then remains alive so
  # audit_pgid is still an owned group identity during teardown.
  group_started_at="$(date +%s)"
  start_audit_group_event_channel || return 1
  if audit_group_uses_controller && ! audit_group_open_controller "$audit_stderr_dir"; then
    stop_audit_group_event_monitor >/dev/null 2>&1 || true
    return 1
  fi
  audit_launching=true
  set -m
  if [[ -n "$pending_cancel_code" ]]; then
    set +m
    audit_launching=false
    cancel_audit "$pending_cancel_code" "$pending_cancel_reason" "$pending_cancel_tombstone"
  fi
  # The lease holder is separate. The leader survives TERM, and on POSIX the
  # controller can still signal the group if the leader dies before cleanup.
  (
    # Only the runner owns the lease-control writer. The audit group cannot keep that
    # channel open after parent cleanup, and model/tool descendants never receive either
    # private protocol descriptor.
    exec 7>&-
    trap - EXIT USR1 USR2
    trap ':' INT TERM
    # A dead event reader must make printf return failure, not terminate this PGID
    # anchor with SIGPIPE before its parent-notification fallback can run.
    trap '' PIPE
    if audit_group_uses_controller && ! audit_group_start_controller "$audit_stderr_dir" 2; then
      exit 125
    fi
    if ! cd "$project_dir"; then
      command_status=125
    else
      printf '%s' "$command_prompt" | "$@" 8>&- 9>&- 2>&4 4>&- >/dev/null
      command_status=$?
    fi
    exec 4>&-
    if ! publish_audit_group_completion "$command_status"; then
      # Preserve the anchor. After exec this process is still the runner's direct child,
      # so getppid() makes the exceptional notification immune to PID reuse.
      exec perl -e '
        my $parent = shift;
        kill "USR2", $parent if getppid() == $parent;
        $SIG{TERM} = sub {};
        $SIG{INT} = sub {};
        select(undef, undef, undef, 0.05) while getppid() == $parent;
      ' "$runner_pid" 9>&-
    fi
    # Preserve this PID/PGID but switch to a parent-bound sleeper. Perl getppid() tracks
    # the real parent (unlike Bash 3 subshell $PPID), and no child `sleep` process is
    # manufactured for residual-member detection to chase.
    exec perl -e '
      my $parent = shift;
      $SIG{TERM} = sub {};
      $SIG{INT} = sub {};
      select(undef, undef, undef, 0.05) while getppid() == $parent;
    ' "$runner_pid" 9>&-
  ) &
  audit_pgid=$!
  audit_group_identity_owned=true
  if audit_group_uses_controller; then exec 12<&- 15>&-; fi
  exec 4>&-
  exec 9>&-
  audit_group_event_write_open=false
  set +m
  audit_launching=false
  if [[ -n "$pending_cancel_code" ]]; then
    cancel_audit "$pending_cancel_code" "$pending_cancel_reason" "$pending_cancel_tombstone"
  fi
  start_request_monitor
  wait "$audit_group_event_monitor_pid" 2>/dev/null || monitor_status=$?
  audit_process_status="$monitor_status"
  audit_group_event_monitor_pid=0
  if (( monitor_status != 0 )); then
    # With the monitor gone, the anchor's completion write fails and it sends USR2 as it
    # tears down. That is expected here; EXIT cleanup still checks the lease for 124.
    (( monitor_status != 124 )) || trap ':' USR2
    if quiesce_audit_group && (( monitor_status == 124 \
         && $(date +%s) >= group_started_at + audit_stop_seconds )); then
      audit_supervisor_expired=true
    fi
    trap 'request_cancel 143 "the audit ownership lease was lost" true' USR2
    return 1
  fi
  quiesce_audit_group
}

# The model command ended without a usable completion. Exit 124 tells Stop that the
# runner's own deadline ended it; EXIT cleanup turns 124 into 1 unless history records it.
fail_audit_group() {
  rm -f "$audit_output_file"
  remove_owned_verdict while-current
  echo "run-verdict-audit.sh: auditor process group ended without a usable completion" >&2
  if [[ "$audit_supervisor_expired" == true ]]; then
    if ! audit_request_is_current; then
      cancel_audit 130 "the audit generation was revoked at its deadline"
    fi
    printf 'run-verdict-audit.sh: the audit reached its %s-second deadline\n' \
      "$audit_stop_seconds" >&2
    exit 124
  fi
  exit 1
}

fail_audit_publication() {  # diagnostic
  if ! audit_request_is_current; then
    cancel_audit 130 "the audit generation was revoked during publication"
  fi
  printf 'run-verdict-audit.sh: %s\n' "$1" >&2
  exit 1
}

export VERDICT_AUDITOR_OUTPUT_FILE="$audit_output_file"
export VERDICT_AUDITOR_GENERATION="$audit_generation"
audit_skill="$tooling_root/.agents/skills/boxlite-verdict-audit/SKILL.md"
transcript_guide="${audit_skill%/*}/references/transcripts.md"
for instruction_file in "$spec_file" "$audit_skill" "$transcript_guide"; do
  if [[ ! -r "$instruction_file" ]]; then
    printf 'run-verdict-audit.sh: missing %s — cannot load the audit procedure.\n' \
      "$instruction_file" >&2
    exit 2
  fi
done
# Headless prompts have no source-file location for relative skill references.
spec_body="Audit skill location JSON: $(jq -nc --arg path "$audit_skill" '{path:$path}')"
spec_body+=$'\n\n'"$(strip_frontmatter "$spec_file")"$'\n\n'"$(strip_frontmatter "$audit_skill")"
if [[ "$audit_runner" == override ]]; then
  audit_route=override
  # The stable procedure comes first so repeated headless audits can reuse that prefix;
  # only the bounded runner task and its JSON input vary by generation.
  audit_prompt="${spec_body}"$'\n\n'"${audit_prompt}"
  audit_started=true
  remove_owned_verdict
  rm -f "$audit_output_file"
  if ! run_in_audit_group \
      "$audit_prompt" \
      perl -e 'alarm shift; exec @ARGV' "$audit_backstop_seconds" \
        env AUDITOR_MODEL="$auditor_model" AUDITOR_EFFORT="$auditor_effort" \
        bash -c "$VERDICT_AUDITOR_CMD"; then
    fail_audit_group
  fi
elif [[ "$audit_runner" == claude ]]; then
  audit_route=claude
  audit_started=true
  remove_owned_verdict
  rm -f "$audit_output_file"
  auditor_model_claude_args
  claude_env=(env)
  [[ "$auditor_effort" == unset ]] || claude_env+=(-u CLAUDE_CODE_EFFORT_LEVEL)
  # Safe mode retains OAuth/keychain auth while dropping project/plugin/memory/hook
  # context. Replace the coding-agent prompt with the stripped auditor procedure and
  # expose its audit tools; --name suppresses a separate title request. The driver's
  # alarm is the portable outer timeout for the complete agent/tool loop.
  # --tools only declares the set; it grants nothing. Print mode has no approver and
  # --safe-mode ignores user/project permission settings, so without the explicit
  # --allowedTools grant every listed tool is denied and the auditor cannot write its
  # dossier. Keep both lists identical.
  rm -f "$auditor_model_file"
  export SUBAGENT_MODEL_FILE="$auditor_model_file"
  if ! run_in_audit_group \
      "$audit_prompt" \
      subagent_timed_drive "$audit_timeout_seconds" 30 "$audit_backstop_seconds" "$record_message" \
        "${claude_env[@]}" claude -p --safe-mode --input-format stream-json \
          --output-format stream-json --verbose --replay-user-messages \
          --system-prompt "$spec_body" --tools Read Bash Write TaskStop \
          --allowedTools "Read Bash Write TaskStop" \
          --name verdict-auditor --no-session-persistence \
          ${auditor_model_args[@]+"${auditor_model_args[@]}"}; then
    fail_audit_group
  fi
elif [[ "$audit_runner" == codex ]]; then
  audit_route=codex
  audit_started=true
  remove_owned_verdict
  rm -f "$audit_output_file"
  if ! codex_tree_hash="$(compute_audit_tree_hash)"; then
    remove_owned_verdict while-current
    printf 'run-verdict-audit.sh: could not capture the working-tree hash for the read-only Codex auditor.\n' >&2
    exit 1
  fi
  codex_prompt="$(subagent_prompt audit/verdict-codex-delivery "$tooling_root" \
    "spec_body=$spec_body" "audit_prompt=$audit_prompt" "codex_tree_hash=$codex_tree_hash")" || exit 2
  auditor_model_codex_args
  if ! run_in_audit_group \
      "$codex_prompt" \
      perl -e 'alarm shift; exec @ARGV' "$audit_backstop_seconds" \
        "$codex_bin" --ask-for-approval never \
          exec \
          --disable hooks \
          --ignore-user-config \
          ${auditor_model_args[@]+"${auditor_model_args[@]}"} \
          --sandbox read-only \
          --cd "$project_dir" \
          --ephemeral \
          --output-last-message "$audit_output_file" \
          -; then
    fail_audit_group
  fi
else
  printf 'run-verdict-audit.sh: no auditor runner available for host %s.\n' "$audit_host" >&2
  cat >&2 <<'EOF'
Set VERDICT_AUDITOR_CMD (stdin = audit prompt; it must write the requested dossier path)
or install the current host's CLI (Claude or Codex for unknown callers).
As a last resort, execute the procedure in
.agents/skills/boxlite-verdict-audit/SKILL.md with any capable model and have IT write the dossier.
EOF
  exit 2
fi

if ! audit_request_is_current; then
  cancel_audit 130 "the audit generation was revoked before publication"
fi

audit_output_snapshot=""
audit_json=""
if audit_output_snapshot="$(verdict_audit_read_json_snapshot \
    "$audit_output_file" 2>/dev/null)" \
   && [[ "$audit_output_snapshot" == *$'\n'* ]]; then
  audit_json="${audit_output_snapshot#*$'\n'}"
fi
audit_json="$(printf '%s' "$audit_json" \
  | verdict_audit_normalize_dossier 2>/dev/null || true)"
# A custom command may echo the pinned pair it received; an echo that differs means it
# ran at other settings, so its dossier has no authority (design #474).
if [[ "$audit_route" == override && -n "$audit_json" ]]; then
  echoed_pair="$(jq -r '[.auditor_model // "", .auditor_effort // ""] | join(" ")' \
    <<<"$audit_json" 2>/dev/null || echo '?')"
  if [[ "$echoed_pair" == "$auditor_model $auditor_effort" ]]; then
    auditor_observed=matched
  elif [[ "$echoed_pair" != " " ]]; then
    printf 'run-verdict-audit.sh: auditor ran at %s, expected %s %s.\n' \
      "$echoed_pair" "$auditor_model" "$auditor_effort" >&2
    auditor_observed=mismatch
    audit_json=""
  fi
fi
audit_output_generation="$(printf '%s' "$audit_json" \
  | jq -r '.generation // ""' 2>/dev/null || echo '')"
audit_verdict="$(printf '%s' "$audit_json" \
  | jq -r '.verdict // ""' 2>/dev/null || echo '')"
generation_matches=false
[[ "$audit_output_generation" == "$audit_generation" ]] && generation_matches=true

audit_json_is_valid=false
[[ -n "$audit_json" ]] && audit_json_is_valid=true

if [[ "$generation_matches" == true && "$audit_json_is_valid" == true ]]; then
  if [[ "$reflection_pending" == true && -z "$retry_dossier_identity" ]]; then
    audit_reflection_gate "$reflection_context" record "$audit_token" "$audit_json" >/dev/null || exit 1
    reflection_pending=false
  fi
  # Finish fallible prompt cleanup before touching the prior failure or history.
  if [[ -n "$retry_dossier_identity" ]] && ! close_auditor_control "$audit_verdict"; then
    rm -f "$audit_output_file"
    printf 'run-verdict-audit.sh: could not close auditor prompt state.\n' >&2
    exit 2
  fi
  # Promote bytes already parsed from the selected regular inode, never the auditor's
  # pathname. This closes both FIFO blocking and validate-then-rename replacement races.
  audit_verified_file="$(verdict_audit_verified_path "$verdict_file" "$audit_token")" || exit 1
  if ! printf '%s\n' "$audit_json" \
      | verdict_audit_write_exclusive_regular "$audit_verified_file" 2>/dev/null; then
    rm -f "$audit_output_file" 2>/dev/null || true
    remove_owned_verdict while-current
    fail_audit_publication "could not stage verified output for $verdict_file"
  fi
  audit_verified_identity="$(verdict_audit_path_identity \
    "$audit_verified_file" 2>/dev/null)" || audit_verified_identity=""
  rm -f "$audit_output_file" 2>/dev/null || true
  verified_stage_snapshot="$(verdict_audit_read_json_snapshot \
    "$audit_verified_file" 2>/dev/null)" || verified_stage_snapshot=""
  verified_stage_json=""
  [[ "$verified_stage_snapshot" == *$'\n'* ]] \
    && verified_stage_json="${verified_stage_snapshot#*$'\n'}"
  verified_stage_json="$(printf '%s' "$verified_stage_json" \
    | verdict_audit_normalize_dossier 2>/dev/null || true)"
  if [[ -z "$audit_verified_identity" \
     || "$verified_stage_json" != "$audit_json" ]] \
     || ! verdict_audit_selected_identity_matches \
          "$audit_verified_file" "$audit_verified_identity" 2>/dev/null; then
    rm -f "$audit_verified_file" 2>/dev/null || true
    audit_verified_file=""
    audit_verified_identity=""
    fail_audit_publication "verified stage changed before publication"
  fi
  published_identity=""
  if [[ -n "$retry_dossier_identity" ]]; then
    if ! retry_dossier_matches "$verdict_file" || ! audit_request_is_current ||
       ! verdict_audit_exchange_exact "$audit_verified_file" "$verdict_file"; then
      verdict_audit_unlink_if_identity "$audit_verified_file" "$audit_verified_identity" || true
      fail_audit_publication "could not exchange the retained failure for its replacement"
    fi
    # A competing writer may have arrived between selection and exchange.
    # Give that exact inode back if it displaced the selected failure.
    displaced_identity="$(verdict_audit_path_identity "$audit_verified_file")" || displaced_identity=""
    if [[ "$displaced_identity" != "$retry_dossier_identity" ]]; then
      rollback_retry
      fail_audit_publication "a competing verdict arrived during exchange"
    fi
    published_identity="$audit_verified_identity"
  elif [[ -d "$verdict_file" ]] \
     || ! published_identity="$(verdict_audit_link_no_clobber_identity \
          "$audit_verified_file" "$verdict_file" 2>/dev/null)"; then
    rm -f "$audit_verified_file" 2>/dev/null || true
    audit_verified_file=""
    audit_verified_identity=""
    fail_audit_publication "could not promote the audit dossier to $verdict_file"
  fi
  published_snapshot="$(verdict_audit_read_json_snapshot \
    "$verdict_file" 2>/dev/null)" || published_snapshot=""
  published_json=""
  [[ "$published_snapshot" == *$'\n'* ]] \
    && published_json="${published_snapshot#*$'\n'}"
  published_json="$(printf '%s' "$published_json" \
    | verdict_audit_normalize_dossier 2>/dev/null || true)"
  if [[ "$published_identity" != "$audit_verified_identity" \
     || "$published_json" != "$audit_json" ]] \
     || ! verdict_audit_selected_identity_matches \
          "$verdict_file" "$published_identity" 2>/dev/null; then
    if [[ -n "$retry_dossier_identity" ]]; then
      rollback_retry
    else
      remove_verified_publication
    fi
    fail_audit_publication "published dossier changed before acceptance"
  fi
  if ! audit_request_is_current; then
    cancel_audit 130 "the audit generation was revoked during publication"
  fi
  # Readers cannot consume the exchanged dossier while we hold the audit lease.
  if [[ -n "$retry_dossier_identity" ]]; then
    if ! retry_dossier_matches "$audit_verified_file" ||
       ! audit_reflection_gate "$reflection_context" record "$audit_token" "$audit_json" >/dev/null; then
      rollback_retry
      fail_audit_publication "could not commit the replacement audit"
    fi
    reflection_pending=false
  fi
  # EXIT cleanup performs the final lease handshake. It prints success only after that
  # commit point; a late lease failure must never leave a contradictory success line.
  audit_success_pending=true
  exit 0
fi

rm -f "$audit_output_file"
[[ -z "$audit_verified_file" ]] || rm -f "$audit_verified_file"
audit_verified_file=""
audit_verified_identity=""
remove_owned_verdict while-current
echo "run-verdict-audit.sh: audit ran but no fresh dossier was written to $verdict_file" >&2
exit 1
