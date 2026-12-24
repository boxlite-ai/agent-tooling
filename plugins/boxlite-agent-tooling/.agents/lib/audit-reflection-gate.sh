#!/usr/bin/env bash
# Gate adapter. Callers own existing dossier/epoch checks and host-facing output.
# Requires verdict-audit-state.sh, audit-reflection.sh, jq, perl, and git.

# Git history survives prompt changes. Detached checkouts share the HEAD key.
audit_reflection_git_context() { # repo-root session branch commit|push
  local root
  root="$(cd "$1" && pwd -P)" || return 2
  jq -nc --arg root "$root" --arg session "$2" --arg branch "${3:-HEAD}" --arg kind "$4" \
    '{repo_root:$root,session:$session,branch:$branch,gate:$kind}'
}

audit_reflection_gate() { # context-json operation [attempt-id] [bounded JSON payload]
  local context="$1" operation="$2" id="${3:-}" payload="${4:-}"
  local root key scope_key input_key directory path request state history_path snapshot binding current_id
  local session epoch actual_epoch library retained retained_epoch retained_request retained_generation
  library="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || return 2
  # shellcheck source=audit-request.sh
  source "$library/audit-request.sh" || return 2
  # shellcheck source=audit-task-file.sh
  source "$library/audit-task-file.sh" || return 2
  local LC_ALL=C
  [[ -n "$payload" ]] || payload='{}'
  (( ${#context} <= 8192 && ${#payload} <= 1048576 )) || return 2
  root="$(jq -er '.repo_root | strings' <<<"$context")" || return 2
  [[ "$root" == "$(cd "$root" && pwd -P)" && ! -L "$root/.agents" && ! -L "$root/.agents/state" ]] || return 2
  mkdir -p "$root/.agents/state" || return 2
  key="$(printf '%s' "$context" | jq -cS . | verdict_audit_sha256)" || return 2
  directory="$root/.agents/state"
  session="$(jq -r .session <<<"$context")"
  # A context without an epoch is keyed by its subject and survives prompts (design #756).
  epoch="$(jq -r '.epoch // empty' <<<"$context")"
  actual_epoch=0
  if [[ "$session" =~ ^git-[0-9a-f]{40}([0-9a-f]{24})?$ ]] \
     && [[ -e "$directory/verdict-prompt-epoch.$session" || -L "$directory/verdict-prompt-epoch.$session" ]]; then
    actual_epoch="$(verdict_audit_read_single_record "$directory/verdict-prompt-epoch.$session")" \
      || actual_epoch=""
  fi
  if [[ -n "$epoch" ]] \
     && [[ "$operation" == prepare || "$operation" == record || "$operation" == next-action ]] \
     && [[ "$session" =~ ^git-[0-9a-f]{40}([0-9a-f]{24})?$ ]]; then
    [[ -n "$actual_epoch" ]] || return 2
    if [[ "$epoch" != "$actual_epoch" ]]; then
      retained=""
      if [[ "$(jq -r .gate <<< "$context")" == verdict ]]; then
        retained="$(audit_request_context_read "$root" "$session" 2>/dev/null)" || retained=""
      fi
      retained_epoch="$(jq -r '.origin_epoch // empty' <<< "$retained")"
      retained_request="$(jq -r '.request // empty' <<< "$retained")"
      retained_generation="${retained_request%% *}"
      [[ "$retained_epoch" == - ]] && retained_epoch=0
      if [[ "$epoch" != "$retained_epoch" ]] || ! jq -e --arg generation "$retained_generation" \
          '(.binding.generation // .generation) == $generation' <<< "$payload" >/dev/null; then
        printf 'audit-reflection: prompt epoch changed\n' >&2; return 2
      fi
    fi
  fi
  scope_key="$(printf '%s\n%s' "$root" "$session" | verdict_audit_sha256)"
  path="$directory/audit-history-$scope_key-$key.json"
  request="$(jq -nc --argjson context "$context" '{context:$context}')" || return 2
  state="$(printf '%s' "$request" | audit_reflection status "$path")" || return 2
  if [[ "$operation" == next-action ]]; then
    printf '%s' "$request" | audit_reflection "$operation" "$path"
    return $?
  fi
  if [[ "$operation" == inspect ]]; then
    jq -c -L "$library" --arg path "$path" --argjson history_max_bytes "$(audit_reflection_history_limit)" \
      'include "audit-reflection-contract"; include "audit-loop";
      . as $state | {state_path:$path,state:$state,pending:($state.attempts | any(.outcome == null)),
        exhausted:audit_history_exhausted($history_max_bytes),
        unresolved:(($state.attempts[-1].outcome.verdict | IN("PASS","IN_PROGRESS") | not) and
          (any($state.attempts[]; .outcome.verdict | IN("FAIL","ERROR")) or
            any($state.registry[]; .status | IN("open","not_assessed")))),
        reflection_due:(audit_reflection_ready | not),
        recovery:($state | audit_loop_history_view | audit_loop_classify)}' <<<"$state"
    return $?
  fi
  if [[ "$operation" == prepare ]]; then
    # Native callers reuse an outstanding request; its input still has to match.
    if [[ -z "$id" ]]; then
      id="$(jq -r '.attempts[-1] | if .outcome == null then .id // "" else "" end' <<<"$state")"
      [[ -n "$id" ]] || id="$(perl -e 'open my $f,"<","/dev/urandom" or exit 2;
        read($f,my $b,16)==16 or exit 2; print unpack("H*",$b)')" || return 2
    fi
    request="$(printf '%s\n%s\n' "$state" "$payload" | jq -ces --argjson context "$context" --arg id "$id" '
      if length != 2 then error("expected one audit input") else . end |
      .[0] as $state | .[1] |
      {id:$id,binding:.binding,snapshot:.snapshot,deadline:.deadline}
      | . as $input | ([$state.attempts[]? | select(.id == $id) | .input][0]) as $existing
      | if $existing != null and ($existing | del(.deadline)) == ($input | del(.deadline)) then $existing else $input end
      | {context:$context,attempt:.}')" || return 2
    state="$(printf '%s' "$request" | audit_reflection prepare "$path")" || {
      printf 'audit-reflection: inspect %s; submit reflection through scripts/audit-reflection.sh before retrying\n' "$path" >&2
      return 2
    }
    [[ "$(jq -r '.attempts[-1].id' <<<"$state")" == "$id" ]] || return 2
    input_key="$(printf '%s' "$key:$id" | verdict_audit_sha256)" || return 2
    history_path="$directory/audit-input-$scope_key-$key-$input_key.json"
    snapshot="$(jq -cS '.closed=[]' <<<"$state")" || return 2
    if [[ -e "$history_path" || -L "$history_path" ]]; then
      request="$(jq -nc --argjson context "$context" '{context:$context}')" || return 2
      binding="$(printf '%s' "$request" | audit_reflection status "$history_path")" || return 2
      printf '%s\n%s\n' "$state" "$binding" | jq -es '
        .[0].attempts[-1] as $current | .[1] as $input |
        $input.history_hash == $current.history_hash and
        $input.attempts[-1].input == $current.input and
        $input.attempts[-1].reflection_hash == $current.reflection_hash' >/dev/null || return 2
    else
      printf '%s\n' "$snapshot" | verdict_audit_write_exclusive_regular "$history_path" || return 2
    fi
    _audit_reflection_gate_prune "$directory" "$scope_key" "$key" "${epoch:-${actual_epoch:-0}}" "$history_path" \
      || return 2
    jq -nc --arg path "$path" --arg input "$history_path" --arg id "$id" \
      --argjson deadline "$(jq '.attempts[-1].input.deadline' <<<"$state")" \
      '{state_path:$path,history_path:$input,attempt_id:$id,deadline:$deadline}'
    return $?
  fi
  current_id="$(jq -r '.attempts[-1].id // ""' <<<"$state")" || return 2
  [[ -n "$id" && "$id" == "$current_id" ]] || return 2
  if [[ "$operation" == record ]]; then
    request="$(printf '%s\n%s\n' "$state" "$payload" | jq -ces -L "$library" --arg id "$id" '
      include "audit-dossier";
      .[1] as $dossier | .[0] | audit_dossier_record_request($dossier; $id)')" || return 2
  elif [[ "$operation" == error || "$operation" == cancel ]]; then
    request="$(jq -nc --argjson context "$context" --arg id "$id" --arg operation "$operation" \
      --arg evidence "$payload" '{context:$context,id:$id,outcome:{
        verdict:(if $operation == "cancel" then "CANCELED" else "ERROR" end),evidence:$evidence}}')" || return 2
  else return 2; fi
  printf '%s' "$request" | audit_reflection record "$path"
}

# Cancel the open attempt unless its binding equals the optional JSON binding. Hooks
# prepare attempts, so a newer change or another producer must close the stale one.
audit_reflection_cancel_open() {  # context-json reason [binding-json]
  local context="$1" reason="$2" binding="${3:-null}" history id
  history="$(audit_reflection_gate "$context" inspect)" || return 2
  id="$(jq -r --argjson binding "$binding" '.state.attempts[-1] // empty |
    select(.outcome == null and .input.binding != $binding) | .id' <<<"$history")" || return 2
  [[ -z "$id" ]] || audit_reflection_gate "$context" cancel "$id" \
    "$(jq -nc --arg reason "$reason" '$reason')" >/dev/null
}

_audit_reflection_gate_remove() {
  local identity
  [[ -e "$1" || -L "$1" ]] || return 0
  identity="$(verdict_audit_path_identity "$1")" || return 2
  verdict_audit_unlink_if_identity "$1" "$identity"
}

_audit_reflection_gate_prune() { # directory, session key, context key, epoch, active input
  local directory="$1" scope="$2" key="$3" epoch="$4" active="$5"
  local file snapshot identity retired="" record old_key retained context_session context_epoch
  # Only the current immutable input is needed: it embeds all prior cycle evidence.
  for file in "$directory/audit-input-$scope-$key-"*.json; do
    [[ "$file" != "$active" && -e "$file" ]] || continue
    _audit_reflection_gate_remove "$file" || return 2
    _audit_reflection_gate_remove "$file.mutex" || return 2
  done
  for file in "$directory/audit-history-$scope-"*.json; do
    [[ -e "$file" ]] || continue
    identity="$(verdict_audit_path_identity "$file")" || return 2
    snapshot="$(verdict_audit_read_regular_state "$file" "$(audit_reflection_history_limit)" json)" || return 2
    context_session="$(jq -r .context.session <<< "${snapshot#*$'\n'}")"
    context_epoch="$(jq -r '.context.epoch // empty' <<< "${snapshot#*$'\n'}")"
    if [[ -z "$context_epoch" ]]; then
      # A subject-keyed history outlives prompts; retire it only once idle without an open attempt.
      jq -e --argjson cutoff "$(( $(date +%s) - audit_task_file_max_age_minutes * 60 ))" \
        --argjson time "${snapshot%%$'\n'*}" \
        '$time < $cutoff and (.attempts | any(.outcome == null) | not)' \
        <<< "${snapshot#*$'\n'}" >/dev/null || continue
    elif [[ "$context_epoch" == "$epoch" ]]; then
      continue
    fi
    retained="$(audit_request_context_read "${directory%/.agents/state}" "$context_session" 2>/dev/null)" || retained=""
    if [[ -n "$retained" && "$(jq -r .origin_epoch <<< "$retained")" == "$context_epoch" ]]; then continue; fi
    record="$(jq -nc --arg path "$file" --arg identity "$identity" \
      --argjson time "${snapshot%%$'\n'*}" '{path:$path,identity:$identity,time:$time}')" || return 2
    retired+="$record"$'\n'
  done
  while IFS= read -r record; do
    [[ -n "$record" ]] || continue
    file="$(jq -r .path <<<"$record")"; identity="$(jq -r .identity <<<"$record")"
    # A prompt change revoked this context; an overlapping diagnostic writer may
    # retain its replaced inode until the next sweep, never affect live authority.
    verdict_audit_selected_identity_matches "$file" "$identity" || continue
    old_key="${file##*audit-history-$scope-}"; old_key="${old_key%.json}"
    for snapshot in "$directory/audit-input-$scope-$old_key-"*.json; do
      [[ -e "$snapshot" ]] || continue
      _audit_reflection_gate_remove "$snapshot" || return 2
      _audit_reflection_gate_remove "$snapshot.mutex" || return 2
    done
    verdict_audit_unlink_if_identity "$file" "$identity" || continue
    _audit_reflection_gate_remove "$file.mutex" || return 2
  done < <(printf '%s' "$retired" | jq -sc 'sort_by(.time,.path) | reverse | .[4:][]')
}
