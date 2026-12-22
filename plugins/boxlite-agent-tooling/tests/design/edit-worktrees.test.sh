#!/usr/bin/env bash
# Exercise actual manifest commands with different invocation and target approvals.
set -euo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
# shellcheck source=../lib/assert.sh
source "$plugin/tests/lib/assert.sh"
# shellcheck source=fixtures/worker-fixture.sh
source "$plugin/tests/design/fixtures/worker-fixture.sh"
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GH_HOST GH_REPO
export PLUGIN_ROOT="$plugin" CLAUDE_PLUGIN_ROOT="$plugin"
export DOC_RESPONSE="$scratch/doc.json" READS="$scratch/reads"
mkdir "$scratch/bin"
cat > "$scratch/bin/gh" <<'SH'
#!/usr/bin/env bash
printf 'fetch\n' >> "$READS"
cat "$DOC_RESPONSE"
SH
chmod +x "$scratch/bin/gh"
export PATH="$scratch/bin:$PATH"
url=https://github.com/example/project/issues/1
design=$'## TL;DR\n\nCheck every target.\n\n## Scope\n\nRequire worktree approval before editing.'
jq -nc --arg url "$url" --arg body "$design" '{html_url:$url,body:$body}' > "$DOC_RESPONSE"
digest="$(printf '%s' "$design" | shasum -a 256 | awk '{print $1}')"

approve() (
  cd "$1"
  bash "$fixture_cli" register "$url" >/dev/null
  jq -nc --arg sha "$digest" '{content_sha256:$sha,verdict:"PASS",findings:[]}' |
    bash "$fixture_cli" verdict >/dev/null
  jq -nc --arg sha "$digest" '{content_sha256:$sha,advice:[]}' |
    bash "$fixture_cli" advice >/dev/null
)

probe() { # label, cwd, expected exit, tool, path or patch
  local command payload status=0
  command="$(jq -er --arg tool "$4" '.hooks.PreToolUse[] |
    select(.matcher as $m | $tool | test($m)) | .hooks[].command |
    select(contains("preflight-design-doc.sh"))' "$plugin/hooks/$manifest")"
  payload="$(jq -nc --arg cwd "$2" --arg tool "$4" --arg value "$5" '
    {hook_event_name:"PreToolUse",session_id:"owners",cwd:$cwd,tool_name:$tool,
     tool_input:(if $tool=="apply_patch" then {command:$value}
                 elif $tool=="NotebookEdit" then {notebook_path:$value}
                 else {file_path:$value} end)}')"
  : > "$READS"
  (cd "$2" && CLAUDE_PROJECT_DIR="$2" bash -c "$command" <<< "$payload") \
    > "$scratch/out" 2> "$scratch/err" || status=$?
  check_eq "$manifest $1" "$status" "$3"
  if [[ "$status" != "$3" ]]; then head -3 "$scratch/err"; fi
}

add_files() {
  printf '*** Begin Patch\n'
  printf '*** Add File: %s\n+code\n' "$@"
  printf '*** End Patch\n'
}

parent="$scratch/parent"
child="$parent/nested checkout"
other="$scratch/other"
for repo in "$parent" "$other"; do
  git init -qb main "$repo"
  git -C "$repo" -c core.hooksPath=/dev/null -c user.name=test \
    -c user.email=test@example.invalid commit --allow-empty -qm initial
done
git -C "$parent" worktree add -qb nested "$child"
approve "$child"
ln -s "$parent/target.py" "$child/link"
ln -s "$other" "$child/dir-link"
ln -s "$child/file" "$parent/child-link"
move="*** Begin Patch
*** Update File: $child/a.py
*** Move to: $other/moved.py
@@
-a
+b
*** End Patch"
mixed="$(add_files "$child/a.py" "$other/b.py")"
for manifest in hooks.json codex-hooks.json; do
  probe 'approved nested owner' "$parent" 0 Edit "$child/src/new.py"
  probe 'relative path to nested owner' "$parent" 0 NotebookEdit 'nested checkout/a.ipynb'
  probe 'approved caller cannot authorize parent' "$child" 2 Write "$parent/a.py"
  check_contains 'deny identifies affected checkout' "$(cat "$scratch/err")" "$parent"
  probe 'independent target requires approval' "$child" 2 MultiEdit "$other/file"
  probe 'unapproved second owner' "$child" 2 apply_patch "$mixed"
  probe 'unapproved first owner' "$child" 2 apply_patch "$(add_files "$other/b.py" "$child/a.py")"
  probe 'move destination needs approval' "$child" 2 apply_patch "$move"
  probe 'file link destination' "$child" 2 Edit "$child/link"
  probe 'directory link destination' "$child" 2 Write "$child/dir-link/new.py"
  probe 'link location needs approval' "$child" 2 Write "$parent/child-link"
  probe 'missing patch targets' "$child" 2 apply_patch '*** Begin Patch'
  probe 'empty second header' "$child" 2 apply_patch "$(add_files "$child/a.py" '')"
  probe 'unknown path cannot borrow approval' "$child" 2 Write ''
  probe 'control characters cannot split a target' "$child" 2 Write "$scratch/"$'x\ry'
  GIT_DIR="$parent/.git" GIT_WORK_TREE="$parent" \
    probe 'inherited Git context cannot choose the binding' "$parent" 0 Write "$child/new.py"
done
if compgen -G "$other/.agents/state/design-gate-block-*.json" >/dev/null; then
  ok 'recovery block belongs to the unapproved worktree'
else
  bad 'recovery block missing in target worktree'
fi
approve "$other"
for manifest in hooks.json codex-hooks.json; do
  probe 'unapproved caller, two approved owners' "$parent" 0 apply_patch "$mixed"
  probe 'move between approved owners' "$parent" 0 apply_patch "$move"
  probe 'one check per owner including scratch' "$parent" 0 apply_patch \
    "$(add_files "$other/a" "$scratch/notes" "$child/c" "$other/b")"
  check_eq 'two distinct live checks' "$(grep -c fetch "$READS" || :)" 2
done
git -C "$other" switch -qc changed
probe 'stale second approval' "$child" 2 apply_patch "$mixed"
assert_result
