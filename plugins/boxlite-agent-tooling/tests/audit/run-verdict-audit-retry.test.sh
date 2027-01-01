#!/usr/bin/env bash
# Real same-generation retries, including history and publication interference.
set -euo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
runner="$plugin/.agents/hooks/audit/run-verdict-audit.sh"
# shellcheck source=../../.agents/lib/verdict-audit-state.sh
source "$plugin/.agents/lib/verdict-audit-state.sh"
# shellcheck source=../../.agents/lib/audit-request.sh
source "$plugin/.agents/lib/audit-request.sh"
scratch="$(mktemp -d)"
scratch="$(cd "$scratch" && pwd -P)"
trap 'rm -rf "$scratch"' EXIT
fail=0
check() {
  if [[ "$2" == "$3" ]]; then
    printf 'PASS: %s\n' "$1"
  else
    printf 'FAIL: %s (got=%s want=%s)\n' "$1" "$2" "$3" >&2
    fail=$((fail + 1))
  fi
}
export VERDICT_AUDITOR_CMD="bash $plugin/tests/audit/fixtures/audit-history-auditor.sh"
export AUDITOR_PROMPT_AFTER_SECONDS=0
generation=171-1-1
for scenario in pass fail replacement newer in_place fifo symlink directory revoked history \
    crash timeout malformed publication busy gap interrupted exchange cleanup close rollback; do
  mkdir "$scratch/$scenario"
  cd "$scratch/$scenario"
  git init -q
  git config user.email test@example.test
  git config user.name tester
  printf '.agents/state/\n' > .gitignore
  git add .gitignore
  git -c core.hooksPath=/dev/null commit -qm base
  export CLAUDE_PROJECT_DIR="$PWD"
  mkdir -p .agents/state
  scope="$(verdict_audit_scope_identity retry-session "$PWD")"
  stable="$PWD/.agents/state/last-verdict.json.$scope"
  request="$PWD/.agents/state/verdict-request.$scope"
  printf '%s %s cksum-1-1\n' "$generation" "$(( $(date +%s) + 600 ))" > "$request"
  printf '1\n' > ".agents/state/verdict-prompt-epoch.$scope"
  printf '{"type":"assistant","message":{"content":[{"type":"text","text":"Tests pass."}]}}\n' \
    > .agents/state/transcript.jsonl
  if [[ "$scenario" =~ ^(publication|busy|gap|crash|interrupted)$ ]]; then
    printf '%s %s cksum-%s\n' "$generation" "$(( $(date +%s) + 600 ))" \
      "$(printf 'Tests pass.' | cksum | tr ' \t' '--')" > "$request"
    printf '170-1-1\n' > ".agents/state/verdict-prompt-epoch.$scope"
    audit_request_context_write "$PWD" "$scope" "$(cat "$request")" 170-1-1
    export TEST_STOP="$plugin/.agents/hooks/audit/preflight-verdict-check.sh"
    jq -nc --arg path "$PWD/.agents/state/transcript.jsonl" \
      '{session_id:"retry-session",transcript_path:$path,hook_event_name:"Stop"}' > .agents/state/stop.json
    cat > .agents/state/stop.sh <<'STOP'
BASH_ENV='' VERDICT_GATE_HARD_BLOCK=1 VERDICT_CLASSIFIER_CMD=false VERDICT_AUDITOR_CMD=false \
  bash "$TEST_STOP" <.agents/state/stop.json >.agents/state/stop.out 2>.agents/state/stop.err
printf '%s\n' "$?" >.agents/state/stop.rc
STOP
  fi
  TEST_HISTORY_VERDICT=FAIL bash "$runner" "$PWD/.agents/state/transcript.jsonl" \
    retry-session "$generation" > .agents/state/first.out 2> .agents/state/first.err
  cp "$stable" .agents/state/original.json
  original_identity="$(verdict_audit_path_identity "$stable")"
  cat > .agents/state/interfere.sh <<'INTERFERE'
if [[ -z "${RETRY_TEST_OWNER:-}" ]]; then
  export RETRY_TEST_OWNER="$$"
  retry_interfere() {
    if [[ "$$" == "$RETRY_TEST_OWNER" && "$RETRY_SCENARIO" == interrupted &&
          "$BASH_COMMAND" == 'published_json=""' ]]; then
      # Simulate runner death after promotion, without any EXIT cleanup.
      trap - EXIT
      exit 9
    fi
    if [[ ("$RETRY_SCENARIO" == cleanup || "$RETRY_SCENARIO" == close) && "$BASH_COMMAND" == *'bash "$auditor_control" external-stop'* ]]; then
      auditor_control=/dev/null/missing
    fi
    local boundary='published_identity=""'
    if [[ "$RETRY_SCENARIO" == rollback ]]; then
      [[ "${FUNCNAME[1]:-}" == rollback_retry ]] || return 0
      case "$BASH_COMMAND" in
        'verdict_audit_exchange_exact '*|'verdict_audit_unlink_if_identity '*) boundary="$BASH_COMMAND" ;;
        *) return 0 ;;
      esac
    elif [[ "$RETRY_SCENARIO" == exchange ]]; then
      boundary='verdict_audit_exchange_exact "$audit_verified_file" "$verdict_file"'
    fi
    [[ "$$" == "$RETRY_TEST_OWNER" && "$BASH_COMMAND" == "$boundary" \
      && ! -e "$CLAUDE_PROJECT_DIR/.agents/state/barrier" ]] || return 0
    touch "$CLAUDE_PROJECT_DIR/.agents/state/barrier"
    case "$RETRY_SCENARIO" in
      replacement|newer|exchange|rollback)
        jq --arg scenario "$RETRY_SCENARIO" \
          '.findings=["concurrent result"] | if $scenario != "replacement" then .generation="171-2-2" else . end' \
          .agents/state/original.json > "$verdict_file.new"
        mv "$verdict_file.new" "$verdict_file"
        ;;
      in_place)
        contents="$(jq '.findings=["concurrent result"]' "$verdict_file")"
        printf '%s\n' "$contents" > "$verdict_file"
        ;;
      fifo|symlink|directory)
        mv "$verdict_file" "$verdict_file.original"
        case "$RETRY_SCENARIO" in
          fifo) mkfifo "$verdict_file" ;;
          symlink) ln -s "$verdict_file.original" "$verdict_file" ;;
          directory) mkdir "$verdict_file" ;;
        esac
        ;;
      revoked) rm -f "$audit_request_file" ;;
      publication)
        # Stop races promotion while the live runner still holds its lease.
        verdict_audit_link_no_clobber_identity() {
          bash .agents/state/stop.sh
          return 1
        }
        verdict_audit_exchange_exact() {
          bash .agents/state/stop.sh
          return 1
        }
        ;;
    esac
  }
  set -T
  trap retry_interfere DEBUG
fi
INTERFERE
  retry_verdict=PASS
  [[ "$scenario" != fail ]] || retry_verdict=FAIL
  command="$VERDICT_AUDITOR_CMD"
  if [[ "$scenario" == history || "$scenario" == rollback ]]; then
    # shellcheck disable=SC2016 # Expanded by the model seam's child shell.
    command+='; jq '\''.history_review.dispositions=[]'\'' "$VERDICT_AUDITOR_OUTPUT_FILE" > "$VERDICT_AUDITOR_OUTPUT_FILE.bad"; mv "$VERDICT_AUDITOR_OUTPUT_FILE.bad" "$VERDICT_AUDITOR_OUTPUT_FILE"'
  fi
  retry_timeout=60
  case "$scenario" in
    gap)
      # A rollback has retired the provisional file and has yet to restore the prior FAIL.
      command="mv '$stable' '$stable.hidden'; bash .agents/state/stop.sh; mv '$stable.hidden' '$stable'; $command"
      ;;
    busy) command="bash .agents/state/stop.sh; $command" ;;
    crash|cleanup) command='cat >/dev/null; exit 7' ;;
    timeout) command='cat >/dev/null; sleep 20'; retry_timeout=1 ;;
    malformed)
      # shellcheck disable=SC2016 # Expanded by the model seam's child shell.
      command='cat >/dev/null; echo invalid > "$VERDICT_AUDITOR_OUTPUT_FILE"' ;;
  esac
  rc=0
  VERDICT_AUDITOR_TIMEOUT="$retry_timeout" \
    RETRY_SCENARIO="$scenario" BASH_ENV="$PWD/.agents/state/interfere.sh" \
    TEST_HISTORY_VERDICT="$retry_verdict" VERDICT_AUDITOR_CMD="$command" \
    bash "$runner" "$PWD/.agents/state/transcript.jsonl" retry-session "$generation" \
    > .agents/state/retry.out 2> .agents/state/retry.err || rc=$?
  case "$scenario" in
    interrupted)
      check "runner exited after promotion" "$rc" 9
      bash .agents/state/stop.sh
      check "interrupted publication blocks" "$(jq -r .decision .agents/state/stop.out)" block
      check "Stop recovers the exact prior FAIL" \
        "$(cmp -s "$stable" .agents/state/original.json && echo yes || echo no)" yes
      check "interrupted publication leaves the finding open" \
        "$(jq -r '.registry[0].status' .agents/state/audit-history-*.json)" open
      ;;
    busy|gap)
      check "$scenario Stop during active retry blocks" "$(jq -r .decision .agents/state/stop.out)" block
      check "$scenario Stop during active retry preserves publication" "$rc" 0
      ;;
    pass|fail)
      check "$scenario retry publishes" "$rc" 0
      check "$scenario published verdict" "$(jq -r .verdict "$stable")" "$retry_verdict"
      check "$scenario retires the prior inode" \
        "$([[ "$(verdict_audit_path_identity "$stable")" != "$original_identity" ]] && echo yes || echo no)" yes
      history_path="$(printf '%s\n' "$PWD"/.agents/state/audit-history-*.json)"
      check "$scenario preserves binding and reconciles F1" \
        "$(jq -r --arg verdict "$retry_verdict" '
          (.attempts | length) == 2 and
          .attempts[0].input.binding == .attempts[1].input.binding and
          .attempts[1].outcome.verdict == $verdict and
          .registry[0].status == (if $verdict == "PASS" then "resolved" else "open" end)
        ' "$history_path")" true
      ;;
    crash|timeout|malformed|publication|cleanup|close)
      expected=1
      [[ "$scenario" != timeout ]] || expected=124
      [[ "$scenario" =~ ^(cleanup|close)$ ]] && expected=2
      if [[ "$scenario" == publication ]]; then
        check "concurrent Stop ran" "$(cat .agents/state/stop.rc)" 0
        check "concurrent Stop blocks before retry commit" "$(jq -r .decision .agents/state/stop.out)" block
      fi
      check "$scenario rejects the retry" "$rc" "$expected"
      check "$scenario retains the original FAIL" \
        "$(cmp -s "$stable" .agents/state/original.json && echo yes || echo no)" yes
      if [[ "$scenario" == crash ]]; then
        bash .agents/state/stop.sh
        check "Stop after a failed retry blocks" "$(jq -r .decision .agents/state/stop.out)" block
        check "Stop after a failed retry preserves the prior FAIL" \
          "$(cmp -s "$stable" .agents/state/original.json && echo yes || echo no)" yes
      fi
      check "$scenario leaves the original finding open" \
        "$(jq -r '.registry[0].status' .agents/state/audit-history-*.json)" open
      ;;
    revoked) check 'revocation cancels retry' "$rc" 130 ;;
    history)
      check 'unreconciled PASS rejected' "$rc" 1
      check 'history rejection retains prior FAIL' "$(cat "$stable")" "$(cat .agents/state/original.json)"
      ;;
    *)
      check "$scenario blocks handoff" "$rc" 1
      check "$scenario reaches handoff boundary" "$([[ -e .agents/state/barrier ]] && echo yes || echo no)" yes
      case "$scenario" in
        fifo) preserved="$([[ -p "$stable" ]] && echo yes || echo no)" ;;
        symlink) preserved="$([[ -L "$stable" ]] && echo yes || echo no)" ;;
        directory) preserved="$([[ -d "$stable" ]] && echo yes || echo no)" ;;
        *) preserved="$(jq -r '.findings == ["concurrent result"]' "$stable")" ;;
      esac
      case "$scenario" in fifo|symlink|directory) expected=yes ;; *) expected=true ;; esac
      check "$scenario preserves competing state" "$preserved" "$expected"
      ;;
  esac
done
exit "$(( fail > 0 ))"
