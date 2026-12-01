#!/usr/bin/env bash
# Requires verdict-audit-state.sh. A push snapshot pins a separate target for each ref update.
audit_targets() (  # plugin, repo root, commit|push, branch, head, push diff hash
  local target path scratch
  if [[ "$3" == push ]]; then
    if [[ -z "${6:-}" ]]; then printf '[]\n'; return; fi
    path="$(git -C "$2" rev-parse --path-format=absolute --git-path codex-audit/last-push-audit-context.diff)" || return 1
    scratch="$(mktemp -d)" || return 1
    trap 'rm -f "$scratch/context"; rmdir "$scratch"' EXIT
    verdict_audit_copy_regular_state "$path" "$scratch/context" 16777216 >/dev/null || return 1
    [[ "$(verdict_audit_sha256 < "$scratch/context")" == "$6" ]] || return 1
    sed -n 's/^## audit-target //p' "$scratch/context" | jq -cs .
  elif target="$(python3 -I "$1/scripts/audit-target.py" "$2" "$4" "$5" 2>/dev/null)"; then
    jq -c '[.]' <<<"$target"
  else
    printf '[]\n'
  fi
)

audit_target_defect_history() {  # root, verified targets; optional dossier replaces each head's assessment
  local lib directory
  lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || return 1
  directory="$(git -C "$1" rev-parse --absolute-git-dir)/agent-tooling-target-transaction" || return 1
  [[ ! -L "$directory" ]] && mkdir -p "$directory" || return 1
  verdict_audit_locked_directory "$directory" bash -c '
    source "$1/verdict-audit-state.sh" && source "$1/audit-target.sh" && shift && _audit_target_defect_history "$@"
  ' audit-target "$lib" "$@"
}

_audit_target_defect_history() { # caller holds the transaction while reassessing and recording all refs
  local directory target key file entry index=0 prior='[]'
  directory="$(git -C "$1" rev-parse --absolute-git-dir)" || return 1
  while IFS= read -r target; do
    key="$(jq -c '[.host,.head_repo,.head_ref]' <<<"$target" | verdict_audit_sha256)" || return 1
    file="$directory/agent-tooling-target-defects-$key.json"
    if [[ -n "${3:-}" ]]; then
      if [[ -e "$file" || -L "$file" ]]; then
        entry="$(verdict_audit_read_json_snapshot "$file")" || return 1
        jq -e -L "$(dirname "${BASH_SOURCE[0]}")" --argjson entry "${entry#*$'\n'}" --argjson index "$index" \
          'include "target-defects"; .target_defects=[.target_defects[]? | select(.target_index==$index)]
           | reassesses_target_defects($entry.defects)' <<<"$3" >/dev/null || return 1
      fi
      entry="$(jq -c --argjson target "$target" --argjson index "$index" \
        '{target:$target,defects:[.target_defects[]? | select(.target_index==$index)]}' <<<"$3")" || return 1
      if [[ -e "$file" || "$(jq '.defects|length' <<<"$entry")" != 0 ]]; then
        printf '%s\n' "$entry" | verdict_audit_write_atomic "$file" || return 1
      fi
    elif [[ -e "$file" || -L "$file" ]]; then
      entry="$(verdict_audit_read_json_snapshot "$file")" || return 1
      prior="$(jq -c --argjson entry "${entry#*$'\n'}" '. + [$entry]' <<<"$prior")" || return 1
    fi
    index=$((index + 1))
  done < <(jq -c '.[]' <<<"$2")
  printf '%s\n' "$prior"
}
