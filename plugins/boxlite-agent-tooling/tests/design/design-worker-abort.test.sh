#!/usr/bin/env bash
# `abort` changes only the worker record its task owns; an unreadable record names itself.
set -uo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../lib/assert.sh
source "$plugin/tests/lib/assert.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
unset GIT_DIR GIT_WORK_TREE
git -C "$scratch" init -q
record="$(git -C "$scratch" rev-parse --absolute-git-dir)/agent-tooling-design-worker.json"
owner="$(printf 'c%.0s' {1..32})"
other="$(printf 'd%.0s' {1..32})"

write_record() {  # status
  jq -nc --arg status "$1" --arg task "$owner" '{expires:1030,review_deadline:1000,role:"auditor",
    snapshot:{},status:$status,task_id:$task,task_sha256:("a"*64),worker_sha256:("b"*64)}' >"$record"
}

abort() {  # task ID -> exit status
  printf '{"task_id":"%s"}' "$1" | bash "$plugin/.agents/hooks/design-worker-state.sh" abort "$scratch" \
    >/dev/null 2>"$scratch/stderr"
}

# A run whose claim was refused aborts a consumed record it never owned.
write_record consumed
before="$(cat "$record")"
abort "$other"; status=$?
check_eq "foreign abort of a consumed record exits 0" "$status" 0
check_eq "foreign abort keeps the consumed record" "$(cat "$record")" "$before"

# A run whose assignment expired aborts after another run claimed the record.
write_record pending
before="$(cat "$record")"
abort "$other"; status=$?
check_eq "stale abort exits 0" "$status" 0
check_eq "stale abort keeps the new owner's pending record" "$(cat "$record")" "$before"

# The owner still releases its own assignment.
write_record pending
abort "$owner"; status=$?
check_eq "owner abort exits 0" "$status" 0
check_eq "owner abort marks the record aborted" "$(jq -r .status "$record")" aborted

# An unreadable record fails the snapshot with a diagnostic that names it.
: >"$record"
bash -c 'for name in verdict-audit-state reply-summary concise-writing design-doc; do
    source "$1/.agents/lib/$name.sh" || exit 2
  done
  design_doc_transaction "$2" snapshot "$2"' fixture "$plugin" "$scratch" >/dev/null 2>"$scratch/stderr"
check_eq "an empty record fails the snapshot" "$?" 1
check_contains "the snapshot reports an unreadable record" "$(cat "$scratch/stderr")" \
  'design worker record is unreadable or malformed'
check_contains "the snapshot names the record's path" "$(cat "$scratch/stderr")" "$record"

assert_result
