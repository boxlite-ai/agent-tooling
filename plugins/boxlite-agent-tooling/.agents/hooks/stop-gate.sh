#!/usr/bin/env bash
# Stop hook: confirmations and final-response checks run in sequence, so they
# never race as separate Stop hooks would:
#   1. On the initial Stop, check questions for a researched recommendation, check
#      prose structure and require a short TL;DR above 80 words. A single JSON object
#      skips these prose checks. Ledger reminders still apply to every nonempty reply.
#      One block lists every correction; the retry is never checked again.
#   2. A pending timed confirmation resumes the agent; expiry selects its fallback.
#   3. Audited work left uncommitted or unpushed resumes the agent once per work
#      state.
#   4. preflight-verdict-check.sh replaces this process and judges the turn. Its
#      block, error or allow is the answer.
#
# stdin is the host's Stop payload, handed unchanged to the verdict check. stdout,
# stderr, the exit status and signal handling are the verdict check's, as when it was
# the hook itself, except that step 1 blocks with its correction. Missing dependencies
# fail closed.
#
# Tests: bash tests/session/stop-gate.test.sh
set -uo pipefail

hooks_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tooling_root="$(cd "$hooks_dir/../.." && pwd)"
verdict_check="$tooling_root/.agents/hooks/audit/preflight-verdict-check.sh"
raw_payload="$(cat)"

# exec replaces this shell: a signal sent to the hook process reaches the check and its
# own traps, and no EXIT trap runs, so nothing may be left to clean up. The here-string
# adds a newline that the check's $(cat) strips.
run_verdict_check() {
  exec bash "$verdict_check" <<<"$raw_payload"
}

for required_command in jq perl; do
  command -v "$required_command" >/dev/null 2>&1 || { printf 'stop-gate: missing %s\n' "$required_command" >&2; exit 2; }
done
for library in verdict-audit-state.sh reply-summary.sh reply-summary.pl concise-writing.sh audit-ledger.sh; do
  [[ -r "$tooling_root/.agents/lib/$library" ]] || { printf 'stop-gate: missing %s\n' "$library" >&2; exit 2; }
done
# shellcheck source=../lib/verdict-audit-state.sh
source "$tooling_root/.agents/lib/verdict-audit-state.sh"
# shellcheck source=../lib/reply-summary.sh
source "$tooling_root/.agents/lib/reply-summary.sh"
# shellcheck source=../lib/concise-writing.sh
source "$tooling_root/.agents/lib/concise-writing.sh"
# shellcheck source=../lib/audit-ledger.sh
source "$tooling_root/.agents/lib/audit-ledger.sh"

# ── Input: the payload fields this gate reads; anything malformed is the verdict
#    check's to report ─────────────────────────────────────────────────────────
payload="$(printf '%s' "$raw_payload" | jq -ecs '
  if length == 1 and (.[0] | type) == "object" then .[0] else empty end
' 2>/dev/null)" || run_verdict_check
payload_string() { printf '%s' "$payload" | jq -r "if (.$1 | type) == \"string\" then .$1 else \"\" end"; }

# Classify before shell substitution can erase a literal NUL and turn malformed
# text into a valid object. Preserve the original spelling for ledger checks.
classify_reply() {
  perl -MJSON::PP -0777 -e '
    binmode STDIN;
    binmode STDOUT;
    my $text = <STDIN> // "";
    my $object = $text =~ /\A[ \t\r\n]*\{/ && index($text, "\0") < 0
      && ref(eval { decode_json($text) }) eq "HASH";
    $text =~ tr/\0//d;
    print $object ? "object:" : "text:";
    print $text;
  '
}

reply_is_supplied="$(printf '%s' "$payload" | jq -r '(.last_assistant_message | type) == "string"')"
stop_hook_active="$(printf '%s' "$payload" | jq -r '.stop_hook_active == true')"
transcript_path="$(payload_string transcript_path)"
# An explicit empty reply is intentional silence, not missing host data.
if [[ "$reply_is_supplied" != true && -n "$transcript_path" ]]; then
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/stop-gate.XXXXXX")" || exit 2
  trap 'rm -f "$scratch/final-turn.json"; rmdir "$scratch" 2>/dev/null' EXIT
  classified="$(reply_summary_last_text "$transcript_path" "$scratch" | classify_reply)" || {
    printf 'stop-gate: cannot read the final reply for the TL;DR check\n' >&2; exit 2;
  }
  rm -f "$scratch/final-turn.json"; rmdir "$scratch" 2>/dev/null
  trap - EXIT
else
  classified="$(payload_string last_assistant_message | classify_reply)" || exit 2
fi
last_assistant_message="${classified#*:}"
# Every Stop records flagged ordinary questions; only the first Stop asks for corrections.
research_reason=''
if [[ "$classified" != object:* && -n "$last_assistant_message" &&
      ( "$last_assistant_message" == *'?'* || "$last_assistant_message" == *'？'* ) ]]; then
  research_payload="$(printf '%s\n%s' "$(jq -c '{session_id,cwd}' <<<"$raw_payload")" "$last_assistant_message" |
    jq -Rnc 'input | fromjson + {hook_event_name:"Stop",last_assistant_message:([inputs] | join("\n"))}')" || exit 2
  if ! research_output="$(bash "$hooks_dir/question-research.sh" <<<"$research_payload" 2>&1)"; then
    research_reason="${research_output:-Question research check unavailable.}"
  fi
fi
if [[ "$stop_hook_active" != true && -n "$last_assistant_message" ]]; then
  corrections=()
  if [[ "$classified" != object:* ]]; then
    structure_hint=''
    # Stop can request a correction, but it cannot retract already streamed text.
    [[ -z "$research_reason" ]] || corrections+=("$research_reason")
    if ! reply_summary_is_short "$last_assistant_message" \
       && ! summary_error="$(concise_writing_check_summary "$last_assistant_message" first 39)"; then
      corrections+=("$summary_error")
      structure_hint=no-hint  # The TL;DR correction already names the skill.
    fi
    # Structure applies at any length; a checker failure fails closed.
    structure_status=0
    structure_error="$(concise_writing_check_structure "$last_assistant_message" "$structure_hint")" \
      || structure_status=$?
    if (( structure_status == 2 )); then
      printf 'stop-gate: %s\n' "$structure_error" >&2
      exit 2
    fi
    (( structure_status == 0 )) || corrections+=("$structure_error")
  fi
  # Open ledger findings on this branch must be listed by label (design #563).
  if repo_root="$(git -C "${CLAUDE_PROJECT_DIR:-$PWD}" rev-parse --show-toplevel 2>/dev/null)" \
      && branch="$(git -C "$repo_root" branch --show-current 2>/dev/null)" && [[ -n "$branch" ]]; then
    if ! open_labels="$(audit_ledger_open_labels "$repo_root" "$branch")"; then
      corrections+=("The unresolved-findings ledger $(audit_ledger_path "$repo_root") cannot be read; report that in the reply and ask the human to repair it.")
    elif [[ -n "$open_labels" ]]; then
      unlisted="$(perl -0777 -e '
        my $reply = <STDIN> // "";
        print join(" ", grep { $reply !~ /(?<![\w@:.-])\Q$_\E(?![\w])/ } split /\n/, $ARGV[0]);
      ' "$open_labels" <<<"$last_assistant_message")" || exit 2
      [[ -z "$unlisted" ]] || corrections+=("The reply omits open ledger findings: $unlisted. List each label, or tell the human to close one with \`ledger-dismiss: <label> <reason>\`.")
    fi
  fi
  if (( ${#corrections[@]} )); then
    reason="$(printf '%s\n' "${corrections[@]}")"
    jq -nc --arg reason "$reason" '{decision:"block",reason:$reason}'
    exit 0
  fi
fi
# Timed confirmations come first; the first continuation printed ends this Stop.
for continuation_kind in timed:continue-timed-prompts workflow:continue-workflow; do
  continuation_script="$tooling_root/scripts/${continuation_kind#*:}.sh"
  [[ -r "$continuation_script" ]] || {
    printf 'stop-gate: %s continuation missing\n' "${continuation_kind%%:*}" >&2; exit 2;
  }
  continuation="$(printf '%s' "$raw_payload" | bash "$continuation_script")" || exit 2
  if [[ -n "$continuation" ]]; then
    printf '%s\n' "$continuation"
    exit 0
  fi
done

run_verdict_check
