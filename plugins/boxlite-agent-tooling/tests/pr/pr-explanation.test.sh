#!/usr/bin/env bash
# Public-hook regression cases captured from GitHub POST /markdown on 2026-09-26.
set -euo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GH_HOST GH_REPO
git init -q -b feature "$scratch/repo"
git -C "$scratch/repo" -c core.hooksPath=/dev/null -c user.name=test \
  -c user.email=test@example.invalid commit -qm fixture --allow-empty
mkdir -p "$scratch/bin" "$scratch/repo/.agents/state"
export EXPLANATION_FIXTURE="$scratch/render.json"
cat > "$scratch/bin/gh" <<'SH'
#!/usr/bin/env bash
case "$*" in
  'api --hostname github.com markdown --method POST --input - --header Content-Type: application/json; charset=utf-8')
    jq -er --slurpfile fixture "$EXPLANATION_FIXTURE" 'select(.mode == "gfm" and .text == $fixture[0].body) | $fixture[0].html' ;;
  'api --hostname github.com repos/example/repo/issues/1')
    jq -nc '{html_url:"https://github.com/example/repo/issues/1",body:"## TL;DR\n\nDesign the change."}' ;;
  'repo view --json nameWithOwner,defaultBranchRef,url') printf '{"nameWithOwner":"example/repo","url":"https://github.com/example/repo","defaultBranchRef":{"name":"main"}}' ;;
  'api --hostname github.com repos/example/repo/git/ref/heads/main') jq -nc --arg sha "$(git rev-parse HEAD)" '{object:{type:"commit",sha:$sha}}' ;;
  'api --hostname github.com repos/example/repo/compare/'*'...refs%2Fheads%2Ffeature')
    jq -nc --arg sha "$(git rev-parse HEAD)" '{status:"identical",ahead_by:0,behind_by:0,base_commit:{sha:$sha},merge_base_commit:{sha:$sha}}' ;;
  'api --hostname github.com repos/example/repo/compare/'*) jq -nc --arg sha "$(git rev-parse HEAD)" '{base_commit:{sha:$sha},files:[]}' ;;
  'pr view '*) jq -c --arg sha "$(git rev-parse HEAD)" \
    '{body,number:1,url:"https://github.com/example/repo/pull/1",baseRefName:"main",baseRefOid:$sha,headRefOid:$sha,headRefName:"feature",headRepositoryOwner:{login:"example"},headRepository:{name:"repo"},additions:0,deletions:0}' "$EXPLANATION_FIXTURE" ;;
  *) exit 2 ;;
esac
SH
chmod +x "$scratch/bin/gh"
export PATH="$scratch/bin:$PATH" CLAUDE_PROJECT_DIR="$scratch/repo"
cd "$scratch/repo"
# shellcheck source=../lib/pr-target-fixture.sh
source "$plugin/tests/lib/pr-target-fixture.sh"
fixture_push_target
bash "$plugin/scripts/design-doc.sh" register https://github.com/example/repo/issues/1 >/dev/null
pass=0 fail=0
while IFS= read -r fixture; do
  # Keep the captured explanation intact and put fixture metadata in a list.
  fixture="$(jq -c --arg url 'https://github.com/example/repo/issues/1' '
    .body |= sub("\n\nDesign: [^\n]+\n\n";
      "\n\n## Links\n\n- Design: " + $url + "\n- Fixture metadata.\n\n")
    | .html |= sub("\n<p>Design: [^\n]+</p>\n";
      "\n<h2>Links</h2>\n<ul><li>Design: <a href=\"" + $url + "\">" + $url
      + "</a></li><li>Fixture metadata.</li></ul>\n")
  ' <<<"$fixture")"
  printf '%s\n' "$fixture" > "$EXPLANATION_FIXTURE"
  name="$(jq -r .name <<<"$fixture")"
  body="$(jq -r .body <<<"$fixture")"
  valid="$(jq -r .valid <<<"$fixture")"
  for operation in draft create edit ready metadata; do
    case "$operation" in
      draft) command="gh pr create --draft --title 'feat: retry once' --body '$body'" ;;
      create) command="gh pr create --title 'feat: retry once' --body '$body'" ;;
      edit) command="gh pr edit 1 --title 'feat: retry once' --body '$body'" ;;
      ready) command='gh pr ready 1' ;;
      metadata) command='gh pr edit 1 --add-label safe' ;;
    esac
    # A denial must leave the caller's approval state untouched.
    review_state=.agents/state/pr-review-request.json
    if [[ "$valid" == false ]]; then
      printf '{"fixture":"preserve"}\n' > "$review_state"
      cp "$review_state" "$scratch/request-before"
    else
      rm -f "$review_state"
    fi
    output="$(jq -nc --arg command "$command" '{tool_input:{command:$command}}' \
      | bash "$plugin/.agents/hooks/preflight-pr-review.sh")"
    reason="$(jq -r '.hookSpecificOutput.permissionDecisionReason // ""' <<<"$output")"
    if { [[ "$valid" == false && "$reason" == 'PR description requires a nonempty ## How it works section.'* ]] &&
         cmp -s "$review_state" "$scratch/request-before"; } ||
       [[ "$valid" == true && "$operation" == draft && -z "$output" && ! -e "$review_state" ]] ||
       { [[ "$valid" == true && "$operation" != draft && "$reason" == *'Review required'* ]] &&
         jq -e '.status=="pending"' "$review_state" >/dev/null; }; then
      pass=$((pass+1))
    else
      printf 'FAIL %s/%s: valid=%s; %s\n' "$name" "$operation" "$valid" "$output"
      fail=$((fail+1))
    fi
  done
done < "$plugin/tests/pr/fixtures/pr-explanation-render.jsonl"
# Ledger findings for the PR branch must be listed under ## Unresolved findings (design #563).
head7="$(git rev-parse --short=7 HEAD)" ledger=.agents/state/audit-ledger.jsonl
jq -nc --arg head "$(git rev-parse HEAD)" \
  '{gate:"commit",branch:"feature",head:$head,findings:[{id:"F1",severity:"high"}]},
   {gate:"push",branch:"other",head:$head,findings:[{id:"F9",severity:"high"}]}' > "$ledger"
url=https://github.com/example/repo/issues/1
base_html="<h2>Links</h2><p><a href=\"$url\">$url</a></p><h2>How it works</h2><p>Retry once.</p>"
for case in \
  "deny|none|" \
  "deny|quoted|<blockquote><h2>Unresolved findings</h2><p><code>commit@$head7:F1</code></p></blockquote>" \
  "deny|prefix|<h2>Unresolved findings</h2><p><code>commit@$head7:F12</code></p>" \
  "deny|elsewhere|<h2>Notes</h2><p>commit@$head7:F1</p><h2>Unresolved findings</h2><p>None.</p>" \
  "allow|listed|<h2>Unresolved findings</h2><ul><li><code>commit@$head7:F1</code> (high): retry.</li></ul>"; do
  IFS='|' read -r want name extra <<<"$case"
  jq -nc --arg name "$name" --arg html "$base_html$extra" '{name:$name,body:("## TL;DR\n\nLedger " + $name + "."),html:$html}' \
    > "$EXPLANATION_FIXTURE"
  rm -f .agents/state/pr-review-request.json
  output="$(jq -nc --arg command "gh pr create --draft --title 'feat: retry once' --body '## TL;DR

Ledger $name.'" \
    '{tool_input:{command:$command}}' | bash "$plugin/.agents/hooks/preflight-pr-review.sh")"
  reason="$(jq -r '.hookSpecificOutput.permissionDecisionReason // ""' <<<"$output")"
  if { [[ "$want" == allow && -z "$output" ]]; } ||
     { [[ "$want" == deny && "$reason" == 'PR body needs a ## Unresolved findings section'*"missing: commit@$head7:F1 " ]]; }; then
    pass=$((pass+1))
  else
    printf 'FAIL ledger/%s: want %s; %s\n' "$name" "$want" "$output"
    fail=$((fail+1))
  fi
done
printf 'not json\n' > "$ledger"
jq -nc --arg html "$base_html" '{name:"corrupt",body:"## TL;DR\n\nLedger corrupt.",html:$html}' > "$EXPLANATION_FIXTURE"
reason="$(jq -nc '{tool_input:{command:"gh pr create --draft --title '\''feat: retry once'\'' --body '\''## TL;DR\n\nLedger corrupt.'\''"}}' \
  | bash "$plugin/.agents/hooks/preflight-pr-review.sh" | jq -r '.hookSpecificOutput.permissionDecisionReason // ""')"
if [[ "$reason" == 'Cannot read the unresolved-findings ledger'* ]]; then pass=$((pass+1)); else
  printf 'FAIL ledger/corrupt: %s\n' "$reason"; fail=$((fail+1)); fi
rm -f "$ledger"
# Rendered whitespace runs stay linear: each trim matches from the start of its text.
# shellcheck source=../../.agents/lib/pr-description.sh
source "$plugin/.agents/lib/pr-description.sh"
spaces="$(perl -e 'print " " x 200000')"
for case in "0 <h2>How it works</h2><p>a${spaces}b</p>" "1 <h2>How${spaces}x</h2><p>Retry once.</p>"; do
  want="${case%% *}" html="${case#* }" status=0
  start="$(perl -MTime::HiRes=time -e 'print time')"
  _pr_description_check_explanation "$html" >/dev/null || status=$?
  elapsed="$(perl -MTime::HiRes=time -e 'printf "%.3f", time - $ARGV[0]' -- "$start")"
  if [[ "$status" == "$want" ]] && perl -e 'exit($ARGV[0] < 2 ? 0 : 1)' -- "$elapsed"; then
    pass=$((pass+1))
  else
    printf 'FAIL explanation whitespace run: status %s (want %s) in %s s (limit 2 s)\n' \
      "$status" "$want" "$elapsed"
    fail=$((fail+1))
  fi
done
printf '%d passed, %d failed\n' "$pass" "$fail"
[[ "$fail" == 0 ]]
