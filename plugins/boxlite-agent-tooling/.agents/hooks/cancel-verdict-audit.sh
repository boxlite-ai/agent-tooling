#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# UserPromptSubmit hook: rotate authority and retain only unchanged audit work.
#
# The Stop hook launches run-verdict-audit.sh synchronously. This hook never signals a PID
# selected from workspace state. A valid request with unchanged Git bindings may finish
# as prior evidence; otherwise revocation makes the runner cancel its own process group.
#
# Current Codex dispatches UserPromptSubmit at its external UserInput edge and records a
# Stop continuation internally without re-dispatching it. Claude documents this event as
# running before a submitted prompt is processed; live delivery while a synchronous Task
# is still running remains a host behavior to verify end-to-end. Silent no-op is deliberate
# for malformed or unscoped events. The hook must never become an arbitrary-PID signal
# primitive or prevent the newer prompt from entering the task.
set -uo pipefail

for required_command in jq perl; do
  if ! command -v "$required_command" >/dev/null 2>&1; then
    printf 'cancel-verdict-audit.sh: required dependency not found: %s\n' \
      "$required_command" >&2
    exit 2
  fi
done

raw_payload="$(cat)"
payload="$(printf '%s' "$raw_payload" | jq -ecs '
  if length == 1 and (.[0] | type) == "object" then .[0] else empty end
' 2>/dev/null || true)"
if [[ -z "$payload" ]]; then
  printf 'cancel-verdict-audit.sh: expected exactly one JSON hook object.\n' >&2
  exit 1
fi
is_user_prompt_submit="$(printf '%s' "$payload" | jq -r '
  (.hook_event_name | type) == "string" and .hook_event_name == "UserPromptSubmit"
' 2>/dev/null || echo 'false')"
[[ "$is_user_prompt_submit" == "true" ]] || exit 0
session_field_state="$(printf '%s' "$payload" | jq -r '
  if has("session_id") | not then "absent"
  elif (.session_id | type) == "string" and (.session_id | length) > 0 then "valid"
  else "invalid"
  end
' 2>/dev/null || echo 'invalid')"
[[ "$session_field_state" == absent ]] && exit 0
if [[ "$session_field_state" != valid ]]; then
  printf 'cancel-verdict-audit.sh: session_id must be a non-empty string when present.\n' >&2
  exit 1
fi

tooling_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
prompt_text="$(printf '%s' "$payload" | jq -r '
  if (.prompt | type) == "string" then .prompt else "" end
')"
# A launcher may export its own GIT_DIR. Isolate the first lookup as well as the receiver.
if [[ "$prompt_text" =~ ^[[:space:]]*design-decision: ]]; then
  # shellcheck source=../lib/git-environment.sh
  source "$tooling_root/.agents/lib/git-environment.sh" || exit 2
  tooling_git_clear_repository_environment || exit 2
fi
project_dir="${CLAUDE_PROJECT_DIR:-$PWD}"
if ! repo_root="$(git -C "$project_dir" rev-parse --show-toplevel 2>/dev/null)"; then
  printf 'cancel-verdict-audit.sh: project directory is not a Git repository: %s\n' \
    "$project_dir" >&2
  exit 1
fi
project_dir="$(cd "$repo_root" && pwd -P)"
# A human reply ends ordinary-question deadlines; the helper skips host frames itself.
jq -c '{session_id,cwd,hook_event_name,prompt:(.prompt | if type == "string" and length > 8192
    then .[:4096] + "\n" + .[-4096:] else . end)}' <<<"$payload" |
  bash "$tooling_root/.agents/hooks/ordinary-question.sh" >/dev/null ||
  printf 'cancel-verdict-audit.sh: ordinary question deadlines unavailable.\n' >&2
audit_state_lib="$tooling_root/.agents/lib/verdict-audit-state.sh"
if [[ ! -r "$audit_state_lib" ]]; then
  printf 'cancel-verdict-audit.sh: missing %s — cannot scope audit state.\n' \
    "$audit_state_lib" >&2
  exit 1
fi
# shellcheck source=../lib/verdict-audit-state.sh
source "$audit_state_lib"
# shellcheck source=../lib/audit-request.sh
source "$tooling_root/.agents/lib/audit-request.sh" || exit 2
wake_lib="$tooling_root/.agents/lib/hook-wake.sh"
if [[ ! -r "$wake_lib" ]]; then
  printf 'cancel-verdict-audit.sh: missing %s — cannot recognise internal wakes.\n' \
    "$wake_lib" >&2
  exit 1
fi
# shellcheck source=../lib/hook-wake.sh
source "$wake_lib"
# Never transport the session string through command substitution: it strips trailing
# newlines. The shared helper streams the raw JSON value directly into git hash-object.
if ! session_scope="$(verdict_audit_scope_from_hook_payload \
    "$payload" "$project_dir" 2>/dev/null)"; then
  printf 'cancel-verdict-audit.sh: could not derive the session audit scope.\n' >&2
  exit 1
fi

# Claude dispatches UserPromptSubmit for its own task notifications before appending them
# to the transcript, so an internal turn is authenticated from the payload itself, and
# anything not authenticated falls through as a real prompt. A background audit's
# completion arrives as a bare envelope naming its generation, which the control facade
# credits a bounded number of times. The auditor's 30-second escalation and the resume
# after an API error are asyncRewake wakes whose marker rides in the reminder after the
# envelope (.agents/lib/hook-wake.sh): the hook that minted a wake stores only the nonce's
# hash and spends it once, so a missing, forged, reused, or expired marker is a real
# prompt. A valid queued wake remains internal after terminal or prompt state moves on: a
# resumed turn continues the prompt it belongs to.
# The Claude module binds the native origin to the exact text. Validate the
# complete Bash frame before either accepting it or considering auditor credits.
bash_notice=""
if [[ "${BOXLITE_HOOK_HOST:-}" == claude ]]; then
  bash_notice="$(jq -r '
    .prompt as $text
    | select($text | type == "string" and utf8bytelength <= 8192)
    | select($text | test([
        "\\A<task-notification>",
        "<task-id>[A-Za-z0-9][A-Za-z0-9._-]{0,127}</task-id>",
        "<tool-use-id>[A-Za-z0-9][A-Za-z0-9_-]{0,255}</tool-use-id>",
        "<output-file>[^<[:cntrl:]]+</output-file>",
        "<status>(completed|failed)</status>",
        "<summary>Background command \"[^<[:cntrl:]]*\" (completed \\(exit code 0\\)|failed with exit code [0-9]+)</summary>",
        "</task-notification>\\z"
      ] | join("\n")))
    | if .boxlite_verified_bash_notice == $text then "verified" else "unverified" end
  ' <<< "$payload")"
  [[ "$bash_notice" != verified ]] || exit 0
fi
# Spend one completion credit for a generation; status 0 means the prompt is internal.
spend_completion() {  # generation
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]] || return 1
  CLAUDE_PROJECT_DIR="$project_dir" bash "$tooling_root/.agents/hooks/auditor-control.sh" \
    consume-completion "$session_scope" "$1" >/dev/null 2>&1
}
if [[ "$bash_notice" != unverified &&
      "$prompt_text" == '<task-notification>'$'\n'*$'\n</task-notification>' ]]; then
  completion_generation="$(printf '%s' "$prompt_text" | jq -Rer '
    capture("<task-id>(?<generation>[A-Za-z0-9][A-Za-z0-9._-]{0,127})</task-id>").generation
  ' 2>/dev/null || true)"
  spend_completion "$completion_generation" && exit 0
fi
# Claude also hands a finished subagent back as an agent-message frame. The harness
# indents the report, so a column-zero frame line inside it makes the prompt real.
handback_sender="$(printf '%s' "$prompt_text" | perl -e '
  local $/; my @lines = split /\n/, <STDIN>, -1;
  exit 1 unless @lines > 2 && $lines[-1] eq "</agent-message>"
    && $lines[0] =~ /\A<agent-message from="([A-Za-z0-9][A-Za-z0-9._-]{0,127})">\z/;
  my $sender = $1;
  exit 1 if grep { m{\A</?agent-message[\s>]} } @lines[1 .. $#lines - 1];
  print $sender;
' 2>/dev/null)" && spend_completion "$handback_sender" && exit 0
# Spend a wake's nonce with the hook that minted it; status 0 means the prompt is internal.
spend_wake() {  # marker-name owner-hook
  local nonce nonce_hash
  nonce="$(hook_wake_marker "$prompt_text" "$1")" || return 1
  nonce_hash="$(hook_wake_nonce_hash "$nonce")" || return 1
  CLAUDE_PROJECT_DIR="$project_dir" bash "$tooling_root/.agents/hooks/$2" \
    consume-wake "$session_scope" "$nonce_hash" >/dev/null 2>&1
}
spend_wake auditor-wake auditor-control.sh && exit 0
spend_wake api-resume-wake resume-after-api-failure.sh && exit 0

# A validated standalone choice resumes this same cycle; other prompts still revoke it.
# shellcheck source=../lib/git-audit-decision.sh
source "$tooling_root/.agents/lib/git-audit-decision.sh" || exit 2
git_audit_decision_reply "$payload" "$project_dir" "$tooling_root" && exit 0

# A failed confirmation approves nothing; report it to the session and keep the prompt.
# shellcheck source=../lib/user-question.sh
source "$tooling_root/.agents/lib/user-question.sh" || exit 2
if [[ "$prompt_text" =~ \[[0-9a-f]{12}\] &&
      ( "$prompt_text" =~ ^[[:space:]]*"<send_user_message_question_reply>" ||
        "$prompt_text" =~ ^[[:space:]]*(Reviewed,\ proceed|Keep\ draft)\ \[ ) ]]; then
  # shellcheck source=../lib/pr-question-reply.sh
  source "$tooling_root/.agents/lib/pr-question-reply.sh" || exit 2
  if pr_reply_result="$(pr_question_reply "$payload" "$project_dir" "$tooling_root" 2>&1)"; then
    printf '%s\n' "$pr_reply_result"
  else
    printf 'PR confirmation was not recorded. Check the open request, checkout, and deadline.\n'
    [[ -z "$pr_reply_result" ]] || printf '%s\n' "$pr_reply_result"
  fi
fi
if user_question api-match "$tooling_root" "$payload" >/dev/null; then
  if compatibility_record="$(printf '%s' "$payload" |
       bash "$tooling_root/scripts/api-compatibility.sh" record "$project_dir" 2>&1)"; then
    printf '%s\n' "$compatibility_record"
  else
    printf 'api-compatibility: confirmation not recorded: %s\n' "${compatibility_record#api-compatibility: }"
  fi
fi
# The receiver validates typed decisions after internal wakes have been filtered.
if [[ "$prompt_text" =~ ^[[:space:]]*design-decision: ]]; then
  printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$project_dir" \
    bash "$tooling_root/.agents/hooks/design-decision-prompt.sh"
fi
if [[ "$prompt_text" =~ ^[[:space:]]*ledger-dismiss: ]]; then
  printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$project_dir" \
    bash "$tooling_root/.agents/hooks/ledger-dismiss-prompt.sh"
fi

state_dir="$project_dir/.agents/state"
if ! mkdir -p "$state_dir" 2>/dev/null; then
  printf 'cancel-verdict-audit.sh: could not create runtime state directory.\n' >&2
  exit 2
fi
audit_request_file="$(verdict_audit_state_path "$state_dir/verdict-request" "$session_scope")"
audit_publish_mutex_file="${audit_request_file}.publish.mutex"
audit_decision_mutex_file="${audit_request_file}.decision.mutex"
audit_cancellation_prefix="$(verdict_audit_state_path \
  "$state_dir/verdict-canceled" "$session_scope")"
verdict_file="$(verdict_audit_state_path "$state_dir/last-verdict.json" "$session_scope")"
previous_verdict_file="$(verdict_audit_state_path "$state_dir/last-verdict.prev.json" "$session_scope")"
last_uuid_file="$(verdict_audit_state_path "$state_dir/verdict-last-uuid" "$session_scope")"
payload_transcript_file="$(verdict_audit_state_path "$state_dir/verdict-stop-message.jsonl" "$session_scope")"
prompt_epoch_file="$(verdict_audit_state_path "$state_dir/verdict-prompt-epoch" "$session_scope")"
old_prompt_epoch="-"
if [[ -e "$prompt_epoch_file" || -L "$prompt_epoch_file" ]]; then
  # The repair path below already replaces unsafe epoch path types. Such state cannot
  # authorize an override selection, so carry an impossible old epoch into the control
  # transition rather than failing before the established cancellation repair runs.
  old_prompt_epoch="$(verdict_audit_read_single_record "$prompt_epoch_file" 2>/dev/null)" \
    || old_prompt_epoch="invalid"
fi

# Persist the steer before touching any mutex. A Stop invocation snapshots this token on
# entry and refuses every later authority mutation when it changes, so cancellation stays
# effective even if the decision-holder crashes or this hook must return after contention.
retain_audit=false
first_prompt_line="$(printf '%s' "$payload" | jq -r '(.prompt // "") | gsub("\r";"") |
  split("\n") | map(select(test("[^[:space:]]"))) | .[0] // ""')"
if [[ ! "$first_prompt_line" =~ ^force-pass-auditors:[[:space:]]+([^[:space:]].*)$ ]] \
   && audit_request_context_read "$project_dir" "$session_scope" >/dev/null 2>&1; then
  retain_audit=true
fi
prompt_epoch="$$-$(date +%s)-${RANDOM:-0}"
prompt_epoch_written=true
if ! printf '%s\n' "$prompt_epoch" \
    | verdict_audit_write_atomic "$prompt_epoch_file" 2>/dev/null; then
  # A directory, FIFO, or symlink at the epoch pathname must not turn cancellation into
  # a point-in-time delete. Select that exact entry under a quarantine name, retry the
  # regular-file publication, and leave a non-empty quarantined directory untouched.
  # This is recoverable state repair, never recursive deletion.
  prompt_epoch_quarantine="${prompt_epoch_file}.unsafe-$$-${RANDOM:-0}"
  if verdict_audit_rename_exact \
      "$prompt_epoch_file" "$prompt_epoch_quarantine" 2>/dev/null \
     && printf '%s\n' "$prompt_epoch" \
          | verdict_audit_write_atomic "$prompt_epoch_file" 2>/dev/null; then
    rm -f "$prompt_epoch_quarantine" 2>/dev/null || true
    rmdir "$prompt_epoch_quarantine" 2>/dev/null || true
  else
    prompt_epoch_written=false
    if [[ -e "$prompt_epoch_quarantine" || -L "$prompt_epoch_quarantine" ]]; then
      verdict_audit_restore_no_clobber \
        "$prompt_epoch_quarantine" "$prompt_epoch_file" 2>/dev/null || true
    fi
  fi
fi

# Revoke visible authority before any fallible mutex operation. An unsafe gitignored
# mutex path must not leave a superseded request/PASS consumable; the serialized cleanup
# below closes the hidden-quarantine and late-publication races when the mutex is usable.
if [[ "$retain_audit" != true ]]; then
rm -f "$audit_request_file" "$previous_verdict_file" "$last_uuid_file" \
  "$payload_transcript_file" "$verdict_file"
request_context_file="$state_dir/verdict-request-context.json.$session_scope"
rm -f "$request_context_file" 2>/dev/null || rmdir "$request_context_file" 2>/dev/null || true

# The short decision mutex orders UserPromptSubmit against a Stop gate that has hidden a
# dossier under a quarantine pathname. Once held, revoke first so the live runner wakes;
# then wait on its publication lease and clean again so neither a runner promotion nor
# a late out-of-band write can resurrect the abandoned generation. The entire operation lives
# in one Perl process so the decision lock remains held through both cleanup passes.
perl -MFcntl=:DEFAULT,:flock -e '
  my ($decision_path, $publish_path, $request, $previous, $last_uuid,
      $payload_transcript, $cancel_prefix, $verdict, $request_context) = @ARGV;

  sub unlink_prefixed {
    my ($prefix) = @_;
    my $slash = rindex($prefix, "/");
    return if $slash < 0;
    my $directory = substr($prefix, 0, $slash);
    my $basename = substr($prefix, $slash + 1);
    if (opendir(my $dir, $directory)) {
      while (defined(my $entry = readdir($dir))) {
        next unless index($entry, $basename) == 0;
        unlink($directory . "/" . $entry);
      }
      closedir($dir);
    }
  }

  sub unlink_state {
    unlink($request, $previous, $last_uuid, $payload_transcript, $verdict, $request_context);
    unlink_prefixed($cancel_prefix . ".");
    unlink_prefixed($verdict . ".audit-");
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

  $SIG{ALRM} = sub { unlink_state(); exit 0 };
  alarm 3;
  my $decision = open_mutex($decision_path) or exit 2;
  flock($decision, LOCK_EX) or exit 2;
  my @decision_opened = stat($decision);
  my @decision_named = lstat($decision_path);
  exit 2 unless @decision_opened && @decision_named && $decision_opened[3] == 1
    && $decision_opened[0] == $decision_named[0]
    && $decision_opened[1] == $decision_named[1];

  unlink_state();
  # Once revocation is visible, timeout cleanup is safe while this decision mutex remains
  # held: no Stop gate can publish a hidden quarantine after the final cleanup pass.
  $SIG{ALRM} = sub { unlink_state(); exit 0 };
  my $publish = open_mutex($publish_path);
  if ($publish) {
    flock($publish, LOCK_EX) or do { unlink_state(); exit 2 };
    my @publish_opened = stat($publish);
    my @publish_named = lstat($publish_path);
    if (!@publish_opened || !@publish_named || !-f $publish
        || $publish_opened[3] != 1
        || $publish_opened[0] != $publish_named[0]
        || $publish_opened[1] != $publish_named[1]) {
      unlink_state();
      exit 2;
    }
  }
  unlink_state();
  alarm 0;
' "$audit_decision_mutex_file" "$audit_publish_mutex_file" \
  "$audit_request_file" "$previous_verdict_file" "$last_uuid_file" \
  "$payload_transcript_file" \
  "$audit_cancellation_prefix" "$verdict_file" "$request_context_file" \
  >/dev/null 2>&1 || {
    printf 'cancel-verdict-audit.sh: could not serialize audit cancellation.\n' >&2
    exit 1
  }
fi
if [[ "$prompt_epoch_written" != true ]]; then
  printf 'cancel-verdict-audit.sh: could not record the session prompt epoch.\n' >&2
  # UserPromptSubmit exit 2 is the cross-host fail-closed outcome. If cancellation
  # cannot be made durable, the newer prompt must not enter while an older Stop can
  # still recreate authority after this cleanup pass.
  exit 2
fi

# The same UserPromptSubmit edge owns override activation and revocation. Keeping it in
# this hook (rather than a second matching hook) is required because Codex launches
# matching command hooks concurrently: only this process knows the exact old/new epoch
# pair that makes a late selection lose to terminal audit completion.
auditor_control="$tooling_root/.agents/hooks/auditor-control.sh"
if [[ ! -r "$auditor_control" ]]; then
  printf 'cancel-verdict-audit.sh: missing %s — cannot update auditor override state.\n' \
    "$auditor_control" >&2
  exit 2
fi
if ! auditor_control_output="$(printf '%s' "$payload" \
    | CLAUDE_PROJECT_DIR="$project_dir" bash "$auditor_control" \
        handle-prompt "$old_prompt_epoch" "$prompt_epoch" 2>/dev/null)"; then
  printf 'cancel-verdict-audit.sh: could not update auditor override state.\n' >&2
  exit 2
fi
[[ -z "$auditor_control_output" ]] || printf '%s\n' "$auditor_control_output"
exit 0
