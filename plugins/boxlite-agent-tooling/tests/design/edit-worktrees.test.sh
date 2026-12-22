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
plain="$scratch/plain"
git init -qb main "$plain"
for repo in "$parent" "$other"; do
  git init -qb main "$repo"
  git -C "$repo" -c core.hooksPath=/dev/null -c user.name=test \
    -c user.email=test@example.invalid commit --allow-empty -qm initial
  bash "$plugin/tests/design/fixtures/install-tooling.sh" "$repo"
done
mkdir "$parent/.agent-tooling"
printf '%s\n' '{"tooling":{"repository":"boxlite-ai/agent-tooling","ref":"main"}}' > "$parent/.agent-tooling/profile.json"
git -C "$parent" worktree add -qb nested "$child"
git -C "$parent" worktree add -qb sibling "$scratch/sibling"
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
  probe 'independent repo without tooling' "$child" 0 Write "$plain/new.py"
  probe 'unmanaged repo as caller and owner' "$plain" 0 Edit 'local.py'
  check_eq 'no design lookup for an unmanaged owner' "$(cat "$READS")" ""
  check_eq 'no recovery state in the unmanaged repo' "$(git -C "$plain" status --porcelain)" ""
  probe 'unmanaged and approved' "$parent" 0 apply_patch "$(add_files "$plain/a" "$child/b")"
  check_eq 'only the managed owner needs approval' "$(grep -c fetch "$READS" || :)" 1
  probe 'unmanaged then unapproved' "$child" 2 apply_patch "$(add_files "$plain/a" "$other/b")"
  check_contains 'skip to the unapproved worktree' "$(cat "$scratch/err")" "$other"
  probe 'unapproved then unmanaged' "$child" 2 apply_patch "$(add_files "$other/b" "$plain/a")"
  probe 'linked worktree inherits installation only' "$plain" 2 Write "$scratch/sibling/src.py"
  probe 'two linked owners need separate approvals' "$child" 2 apply_patch \
    "$(add_files "$child/a" "$scratch/sibling/b")"
  probe 'approved nested owner' "$parent" 0 Edit "$child/src/new.py"
  probe 'relative path to nested owner' "$parent" 0 NotebookEdit 'nested checkout/a.ipynb'
  probe 'approved caller cannot authorize parent' "$child" 2 Write "$parent/a.py"
  check_contains 'deny identifies affected checkout' "$(cat "$scratch/err")" "$parent"
  probe 'independent managed target requires approval' "$child" 2 MultiEdit "$other/file"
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
approve "$parent"
probe 'main approval cannot cover a linked owner' "$parent" 2 Write "$scratch/sibling/new.py"
probe 'both approved linked owners' "$plain" 0 apply_patch "$(add_files "$child/a" "$parent/b")"
check_eq 'shared installation keeps two live checks' "$(grep -c fetch "$READS" || :)" 2
cache="$parent/.git/agent-tooling"
revision="$(cat "$cache/current")"
mkdir "$child/.agent-tooling"
printf 'invalid\n' > "$child/.agent-tooling/profile.json"
probe 'broken linked profile' "$plain" 2 Write "$child/file"
cp "$parent/.agent-tooling/profile.json" "$child/.agent-tooling/profile.json"
printf '%040d\n' 1 > "$child/.agent-tooling/hold"
probe 'unadopted local hold' "$plain" 2 Write "$child/file"
printf '%s\n' "$revision" > "$child/.agent-tooling/hold"
probe 'matching linked hold' "$plain" 0 Write "$child/file"
printf 'invalid\n' > "$cache/current"
probe 'malformed shared revision' "$child" 2 Write "$parent/file"
check_contains 'repair names the affected worktree' "$(cat "$scratch/err")" "$parent"
mv "$cache/current" "$cache/saved"
probe 'incomplete installation' "$child" 2 Write "$parent/file"
printf '%s\n' "$revision" > "$cache/current"
mv "$cache/$revision" "$cache/offline"
probe 'missing shared checkout' "$plain" 2 Write "$child/file"
mv "$cache" "$scratch/saved-installation"
probe 'profile without installation' "$plain" 2 Write "$parent/file"
check_contains 'missing installation names the target' "$(cat "$scratch/err")" "$parent"
assert_result
