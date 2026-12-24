#!/usr/bin/env bash
# Exercise size enforcement through the existing public PR hook.
set -euo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
git init -q -b feature "$scratch/repo"
git -C "$scratch/repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
SIZE_TEST_BASE="$(git -C "$scratch/repo" rev-parse HEAD)"
git -C "$scratch/repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m feature
SIZE_TEST_HEAD="$(git -C "$scratch/repo" rev-parse HEAD)"
export SIZE_TEST_BASE SIZE_TEST_HEAD
export SIZE_TEST_LINES=401
mkdir -p "$scratch/bin" "$scratch/repo/.agents/state"
cat > "$scratch/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$*" in
  'api --hostname github.com markdown --method POST --input - --header Content-Type: application/json; charset=utf-8') jq -e 'select(.mode == "gfm") | .text | contains("https://github.com/example/repo/issues/123")' >/dev/null || exit 2; printf '<h2>How it works</h2><p>The handler retries a failed call once.</p><a href="https://github.com/example/repo/issues/123">Design</a>' ;;
  'api --hostname github.com repos/example/repo/issues/123') printf '{"html_url":"https://github.com/example/repo/issues/123","body":"## TL;DR\\n\\nDesign and validation."}' ;;
  'repo view --json nameWithOwner,defaultBranchRef,url') printf '{"nameWithOwner":"example/repo","url":"https://github.com/example/repo","defaultBranchRef":{"name":"main"}}' ;;
  'api --hostname github.com repos/example/repo/git/ref/heads/main') jq -nc --arg sha "$SIZE_TEST_BASE" '{object:{type:"commit",sha:$sha}}' ;;
  'api --hostname github.com repos/example/repo/compare/'*'...refs%2Fheads%2Ffeature')
    jq -nc --arg sha "$SIZE_TEST_HEAD" '{status:"identical",ahead_by:0,behind_by:0,base_commit:{sha:$sha},merge_base_commit:{sha:$sha}}' ;;
  'api --hostname github.com repos/example/repo/compare/'*)
    jq -nc --arg base "$SIZE_TEST_BASE" --argjson lines "$SIZE_TEST_LINES" \
      --argjson files "${SIZE_TEST_FILES:-null}" \
      '{base_commit:{sha:$base},files:($files // [{filename:"src/main.sh",additions:$lines,deletions:0}])}' ;;
  'pr view '*)
    jq -nc --arg base "$SIZE_TEST_BASE" --arg head "$SIZE_TEST_HEAD" --argjson lines "$SIZE_TEST_LINES" \
      '{number:42,url:"https://github.com/example/repo/pull/42",baseRefName:"main",baseRefOid:$base,headRefOid:$head,headRefName:"feature",headRepositoryOwner:{login:"example"},headRepository:{name:"repo"},additions:$lines,deletions:0,body:"## TL;DR\n\nFixture summary.\n\n## How it works\n\nRetry failed calls once.\n\nhttps://github.com/example/repo/issues/123"}' ;;
  *) exit 2 ;;
esac
GH
chmod +x "$scratch/bin/gh"
export PATH="$scratch/bin:$PATH"
export CLAUDE_PROJECT_DIR="$scratch/repo"
cd "$scratch/repo"
bash "$plugin/scripts/design-doc.sh" register https://github.com/example/repo/issues/123 >/dev/null
call_hook() {
  jq -nc --arg command "$1" '{tool_input:{command:$command}}' \
    | bash "$plugin/.agents/hooks/preflight-pr-review.sh"
}

# Shell commands can target a checkout other than the hook process directory.
git init -q -b elsewhere "$scratch/other"
git -C "$scratch/other" -c user.email=t@t -c user.name=t commit -q --allow-empty -m other
target_root="$(pwd -P)"
context_command='gh pr create --draft --title "fix: retry calls" --body "## TL;DR

Retry a failed call once.

## How it works

Retry failed calls once. https://github.com/example/repo/issues/123"'
context_hook() {
  jq -nc --arg command "$context_command" --argjson context "$1" \
    '$context | .tool_input.command=$command' \
    | (cd "$scratch/other" && CLAUDE_PROJECT_DIR="$scratch/other" \
       bash "$plugin/.agents/hooks/preflight-pr-review.sh")
}
export SIZE_TEST_LINES=400
plain_context_command="$context_command"
for directory_option in "-C '$target_root'" "--chdir '$target_root'" "--chdir='$target_root'"; do
  context_command="env $directory_option $plain_context_command"
  out="$(context_hook '{}')"
  [[ -z "$out" ]] || {
    printf 'FAIL: literal env directory did not bind the target checkout\n%s\n' "$out" >&2; exit 1;
  }
done
for directory_option in "-C relative" "-C '\$TARGET'" "-C $target_root/*" \
    "-C '$target_root' -C '$target_root'" "-C '$scratch'"; do
  context_command="env $directory_option $plain_context_command"
  out="$(context_hook '{}')"
  [[ "$(jq -r .hookSpecificOutput.permissionDecision <<<"$out")" == deny ]] || {
    printf 'FAIL: unsafe env directory was accepted\n%s\n' "$out" >&2; exit 1;
  }
done
context_command="env -C '$target_root' $plain_context_command"
export SIZE_TEST_LINES=401
out="$(context_hook '{}')"
[[ "$out" == *'PR size: 401 added code lines'* && -f .agents/state/pr-size-shown.json ]]
rm .agents/state/pr-size-shown.json
context_command="env -C '$target_root' gh pr ready"
export SIZE_TEST_LINES=400
out="$(context_hook '{}')"
[[ "$out" == *'Reviewed, proceed'* ]]
[[ "$(jq -r .spec.binding.repo .agents/state/pr-review-request.json)" == "$target_root" ]]
rm .agents/state/pr-review-request.json
context_command="$plain_context_command"
for directory_field in workdir cwd event_cwd; do
  context="$(jq -nc --arg field "$directory_field" --arg root "$target_root" '
    if $field == "event_cwd" then {cwd:$root}
    else {tool_input:{($field):$root}} end')"
  out="$(context_hook "$context")"
  [[ -z "$out" ]] || {
    printf 'FAIL: %s did not select the command checkout\n%s\n' "$directory_field" "$out" >&2
    exit 1
  }
done
context="$(jq -nc --arg root "$target_root" --arg other "$scratch/other" \
  '{cwd:$other,tool_input:{workdir:$root,cwd:$other}}')"
export SIZE_TEST_LINES=401
out="$(context_hook "$context")"
[[ "$out" == *'PR size: 401 added code lines'* ]] || {
  printf 'FAIL: the target checkout escaped size enforcement\n%s\n' "$out" >&2; exit 1;
}
[[ -f .agents/state/pr-size-shown.json && ! -e "$scratch/other/.agents/state/pr-size-shown.json" ]]
rm .agents/state/pr-size-shown.json
export SIZE_TEST_LINES=400
context_command='gh pr ready'
out="$(context_hook "$context")"
[[ "$out" == *'Reviewed, proceed'* ]] || {
  printf 'FAIL: the target checkout escaped review enforcement\n%s\n' "$out" >&2; exit 1;
}
[[ "$(jq -r .spec.binding.repo .agents/state/pr-review-request.json)" == "$target_root" ]]
[[ ! -e "$scratch/other/.agents/state/pr-review-request.json" ]]
rm .agents/state/pr-review-request.json
for invalid in '""' 'false' '42' '[]' '"/nonexistent-pr-checkout"'; do
  context="$(jq -nc --argjson invalid "$invalid" --arg root "$target_root" \
    '{cwd:$root,tool_input:{workdir:$invalid}}')"
  out="$(context_hook "$context")"
  [[ "$out" == *'working directory'* ]] || {
    printf 'FAIL: invalid working directory did not fail closed\n%s\n' "$out" >&2; exit 1;
  }
done
context="$(jq -nc --arg root "$scratch" '{tool_input:{workdir:$root}}')"
out="$(context_hook "$context")"
[[ "$out" == *'working directory is not a Git checkout'* ]] || {
  printf 'FAIL: directory outside Git was accepted\n%s\n' "$out" >&2; exit 1;
}
printf 'pr-size: command checkout selection and enforcement passed\n'
export SIZE_TEST_LINES=401

code_failures=0
check_code_size() { # label, files JSON, expected code lines or unknown
  local label="$1" expected="$3" operation out command
  SIZE_TEST_FILES="$(jq -nc "$2")"
  export SIZE_TEST_FILES
  for operation in create edit ready; do
    case "$operation" in
      create) command='gh pr create --draft --title wip --body "## TL;DR

Fixture change.

## How it works

Retry failed calls once. https://github.com/example/repo/issues/123"' ;;
      edit) command='gh pr edit --add-label documentation' ;;
      ready) command='gh pr ready' ;;
    esac
    rm -f "$scratch/repo/.agents/state/pr-size-shown.json"
    out="$(call_hook "$command")"
    if { [[ "$expected" == unknown && "$out" == *'Cannot determine the exact PR size'* ]]; } \
      || { [[ "$expected" != unknown && "$expected" -gt 400 && "$out" == *"PR size: $expected added code lines"* ]] \
        && [[ "$(jq -r .lines "$scratch/repo/.agents/state/pr-size-shown.json")" == "$expected" ]]; } \
      || { [[ "$expected" != unknown && "$expected" -le 400 ]] \
        && { [[ "$operation" == create && -z "$out" ]] \
          || [[ "$operation" != create && "$out" == *'Reviewed, proceed'* && "$out" != *'PR size:'* ]]; }; }; then
      printf 'PASS: %s / %s\n' "$label" "$operation"
    else
      printf 'FAIL: %s / %s: expected code size %s\n%s\n' "$label" "$operation" "$expected" "$out" >&2
      code_failures=$((code_failures + 1))
    fi
  done
}
check_code_size 'documentation-only comparison' \
  '[{"filename":"README.md","additions":1000,"deletions":500}]' 0
check_code_size 'deletions do not count' \
  '[{"filename":"src/main.sh","additions":400,"deletions":900}]' 400
check_code_size 'test files and tests directories do not count' \
  '["src/main.spec.ts","pkg/main_test.go","tests/main.ts","src/tests/nested/main.go"] | map({filename:.,additions:401,deletions:0})' 0
check_code_size 'similar names remain code' \
  '["src/main.spec.tsx","pkg/main_test.gox","src/mytests/main.go"] | map({filename:.,additions:401,deletions:0})' 1203
check_code_size 'renamed code into tests does not count' \
  '[{"filename":"tests/main.go","previous_filename":"src/main.go","status":"renamed","additions":401,"deletions":0}]' 0
check_code_size 'renamed test into code counts' \
  '[{"filename":"src/main.go","previous_filename":"tests/main.go","status":"renamed","additions":401,"deletions":0}]' 401
check_code_size 'renamed test into prose does not count' \
  '[{"filename":"README.md","previous_filename":"tests/main.go","status":"renamed","additions":401,"deletions":0}]' 0
check_code_size 'mixed comparison at code boundary' \
  '[{"filename":"src/main.sh","additions":180,"deletions":120},{"filename":"tests/main.test.sh","additions":40,"deletions":10},{"filename":"config.yml","additions":220,"deletions":0},{"filename":"docs/guide.rst","additions":2000,"deletions":0}]' 400
check_code_size 'mixed comparison above code boundary' \
  '[{"filename":"src/main.sh","additions":401,"deletions":900},{"filename":"README.md","additions":2000,"deletions":0}]' 401
check_code_size 'assets, data, and lockfiles' \
  '["LICENSE","notes.txt","image.svg","data.csv","package-lock.json","pnpm-lock.yaml","Cargo.lock"] | map({filename:.,additions:900,deletions:0})' 0
check_code_size 'text build and dependency configuration' \
  '["CMakeLists.txt","requirements.txt","requirements-dev.txt","constraints.txt"] | map({filename:.,additions:401,deletions:0}) + [{filename:"README.md",additions:900,deletions:0}]' 1604
check_code_size 'source in documentation directory' \
  '[{"filename":"docs/example.py","additions":401,"deletions":0}]' 401
check_code_size 'extensionless script' \
  '[{"filename":"bin/run","additions":401,"deletions":0}]' 401
check_code_size 'configuration, generated source, MDX, and unfamiliar files' \
  '["package.json","composer.json","config.yml","generated.pb.go","docs/component.mdx","new.lang"] | map({filename:.,additions:401,deletions:0})' 2406
check_code_size 'rename from code to prose' \
  '[{"filename":"guide.md","previous_filename":"main.sh","additions":401,"deletions":0}]' 401
check_code_size 'rename between prose files' \
  '[{"filename":"guide.md","previous_filename":"README.md","additions":900,"deletions":0}]' 0
check_code_size 'missing filename fails closed' \
  '[{"additions":1,"deletions":0}]' unknown
check_code_size 'rename without original filename fails closed' \
  '[{"filename":"README.md","status":"renamed","additions":1,"deletions":0}]' unknown
check_code_size 'malformed excluded entry fails closed' \
  '[{"filename":"README.md","additions":-1,"deletions":0}]' unknown
check_code_size 'possibly truncated files fail closed' \
  '[range(300) | {filename:("doc-"+tostring+".md"),additions:1,deletions:0}]' unknown
unset SIZE_TEST_FILES
[[ "$code_failures" == 0 ]] || exit 1
rm -f "$scratch/repo/.agents/state/pr-size-shown.json" "$scratch/repo/.agents/state/pr-review-request.json"
long_body="$(printf '## TL;DR\n\nFixture change.\n\n## How it works\n\n'; printf 'word %.0s' {1..81})"
out="$(call_hook "gh pr create --title 'feat: validate text first' --body '$long_body'")"
[[ "$out" == *'A sentence has 81 words'* && "$out" != *'401'* \
   && ! -e "$scratch/repo/.agents/state/pr-size-shown.json" ]] \
  || { printf 'FAIL: size lookup preceded invalid-body rejection\n%s\n' "$out" >&2; exit 1; }
create="$plain_context_command"
state="$scratch/repo/.agents/state/pr-size-shown.json"
fail() { printf 'FAIL: %s\n%s\n' "$1" "${out:-}" >&2; exit 1; }
refused() { # label, text the refusal must contain
  out="$(call_hook "$create")"
  [[ "$(jq -r '.hookSpecificOutput.permissionDecision // empty' <<<"$out")" == deny && "$out" == *"$2"* ]] || fail "$1"
}
allowed() { out="$(call_hook "$create")"; [[ -z "$out" ]] || fail "$1"; }

refused '401 lines must pause a draft' 'PR size: 401 added code lines'
for rule in 'You decide' 'keep it whole' 'split-pr-tracking-issue.md' 'Do not wait' 'Should this PR stay whole or be split?'; do
  [[ "$out" == *"$rule"* ]] || fail "the refusal omits: $rule"
done
[[ "$out" != *Deadline* && "$out" != *'timed-user-prompt'* ]] || fail 'the size choice must not start a timer'
[[ -z "$(printf '%s' '{"session_id":"test"}' | bash "$plugin/scripts/continue-timed-prompts.sh")" ]] \
  || fail 'the size choice must not continue the turn at Stop'
allowed 'repeating the command must keep the PR whole'
export SIZE_TEST_LINES=400
allowed '400 lines must pass'

# The choice carries over to the created PR; human review stays separate.
export SIZE_TEST_LINES=401
out="$(call_hook 'gh pr ready')"
[[ "$out" == *'Reviewed, proceed'* && "$out" != *'PR size:'* ]] || fail 'the size choice must not replace review'
review_state="$scratch/repo/.agents/state/pr-review-request.json"
cp "$review_state" "$scratch/pending-review"
jq '.created_at -= 301 | .deadline -= 301' "$scratch/pending-review" > "$review_state"
out="$(call_hook 'gh pr ready')"
[[ "$(jq -r '.hookSpecificOutput.permissionDecision // empty' <<<"$out")" == deny && "$out" == *'timed out'* ]] \
  || fail 'an expired review must refuse'
[[ "$out" == *'review is still required'* ]] || fail 'an expired review must say that review is still required'
cp "$scratch/pending-review" "$review_state"
base="$SIZE_TEST_BASE"
export SIZE_TEST_BASE=1111111111111111111111111111111111111111
allowed 'base movement must keep the choice'
export SIZE_TEST_BASE="$base" SIZE_TEST_LINES=402
refused 'a changed size must pause again' 'PR size: 402 added code lines'
allowed 'the new size pauses once'
printf 'pr-size: agent choice passed\n'

# A damaged record pauses again; a record or prompt that cannot be produced never passes.
printf '{not json\n' > "$state"
refused 'a damaged record must pause again' 'PR size: 402'
allowed 'the replaced record must pass'
rm "$state"; mkdir "$state"
refused 'an unwritable record must refuse' 'Cannot record the PR size'
refused 'an unwritable record must keep refusing' 'Cannot record the PR size'
rmdir "$state"
mkdir "$scratch/incomplete"
cp -R "$plugin/.agents" "$plugin/scripts" "$scratch/incomplete/"
rm "$scratch/incomplete/.agents/prompts/pr/pr-size-choice.md"
for attempt in 1 2; do
  out="$(jq -nc --arg command "$create" '{tool_input:{command:$command}}' \
    | bash "$scratch/incomplete/.agents/hooks/preflight-pr-review.sh" 2>/dev/null)" || true
  [[ "$out" == *'PR size check failed'* && ! -e "$state" ]] || fail "attempt $attempt passed without the size rules"
done

export SIZE_TEST_LINES=400
out="$(GH_REPO=other/repo call_hook "$create")"
[[ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$out")" == deny ]]
out="$(call_hook "${create/--draft/--draft --head other-branch}")"
[[ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$out")" == deny ]]
export SIZE_TEST_HEAD=2222222222222222222222222222222222222222
refused 'a moved head must refuse' 'Cannot determine the exact PR size'
printf 'pr-size: record failures and target checks passed\n'
