#!/usr/bin/env bash
set -euo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
git init -qb main "$scratch/repo"
cd "$scratch/repo"
git config user.name fixture
git config user.email test@example.invalid
git config core.hooksPath "$scratch/empty-hooks"
printf 'first\n' > api.txt
git add .
git commit -qm base
base="$(git rev-parse HEAD)"
git switch -qc release
printf 'target caller\n' > caller.txt
git add .
git commit -qm caller
TIP="$(git rev-parse HEAD)"
export TIP
git switch -qc topic "$base"
printf 'second\n' > api.txt
git add .
git commit -qm candidate
head="$(git rev-parse HEAD)"
git remote add origin https://github.com/example/fork.git
git config branch.topic.agent-tooling-target-repo example/upstream
git config branch.topic.gh-merge-base release
mkdir "$scratch/bin"
export PULLS="$scratch/pulls.json"
export PUBLISHED_HEAD="$head"
printf '[]' > "$PULLS"
cat > "$scratch/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$4" in
  repos/example/fork) printf '{"parent":"example/upstream"}' ;;
  repos/example/fork/pulls\?*) printf '[]' ;;
  repos/example/fork/git/ref/heads/topic) jq -nc --arg sha "$PUBLISHED_HEAD" '{object:{type:"commit",sha:$sha}}' ;;
  repos/example/upstream/pulls\?*) cat "$PULLS" ;;
  repos/example/upstream/git/ref/heads/release) jq -nc --arg sha "$TIP" '{object:{type:"commit",sha:$sha}}' ;;
  *) exit 2 ;;
esac
GH
chmod +x "$scratch/bin/gh"
export PATH="$scratch/bin:$PATH"
target() { python3 -I "$plugin/scripts/audit-target.py" "$PWD" topic "$head"; }
pinned="$(target)"
jq -e --arg tip "$TIP" --arg ancestor "$base" --arg candidate "$head" \
  '.tip==$tip and .ancestor==$ancestor and .candidate==$candidate and .ref=="release"
    and .repo=="example/upstream" and .head_repo=="example/fork"' <<<"$pinned" >/dev/null
printf 'staged interface\n' > api.txt
git add api.txt
printf 'unrelated worktree edit\n' > api.txt
python3 -I "$plugin/scripts/audit-integration.py" "$PWD" "$pinned" "$(git write-tree)" > "$scratch/deltas"
grep -q '^Integrated candidate against target' "$scratch/deltas"
grep -q '^+staged interface' "$scratch/deltas"
if grep -Eq 'unrelated worktree edit|^-target caller' "$scratch/deltas"; then exit 1; fi
jq -nc --arg sha "$TIP" '[{head:{ref:"topic",repo:{full_name:"example/fork"}},
  base:{ref:"release",sha:$sha,repo:{full_name:"example/upstream"}}}]' > "$PULLS"
[[ "$(target)" == "$pinned" ]]
git config --unset branch.topic.agent-tooling-target-repo
[[ "$(target)" == "$pinned" ]]
git config branch.topic.agent-tooling-target-repo example/upstream
refresh() { python3 -I "$plugin/scripts/audit-target.py" "$PWD" topic "$head" origin topic "$(git remote get-url origin)" published; }
[[ "$(refresh)" == "$pinned" ]]
if PUBLISHED_HEAD="$base" refresh; then exit 1; fi
[[ "$(TIP="$base" refresh)" != "$pinned" ]]
# Record the independent assessment and carry both observations into a retargeted review.
# shellcheck source=../../.agents/lib/verdict-audit-state.sh
source "$plugin/.agents/lib/verdict-audit-state.sh"
# shellcheck source=../../.agents/lib/audit-target.sh
source "$plugin/.agents/lib/audit-target.sh"
targets="$(jq -c '[.]' <<<"$pinned")"
assessment="$(jq -nc --arg tip "$TIP" '{target_defects:[{id:"F1",severity:"high",tip:$tip,target_index:0,
  baseline:"caller.txt:1",candidate:"caller.txt:1",rationale:"Existing caller is outside the changed interface."}]}')"
audit_target_defect_history "$PWD" "$targets" "$assessment" >/dev/null
audit_target_defect_history "$PWD" "$targets" | jq -e '.[0].defects[0].severity=="high"' >/dev/null
git config branch.topic.gh-merge-base other
if target; then exit 1; fi
git config branch.topic.gh-merge-base release
jq '. + .' "$PULLS" > "$scratch/duplicate"
mv "$scratch/duplicate" "$PULLS"
if target; then exit 1; fi
printf '[]' > "$PULLS"
export TIP="$base"
[[ "$(target)" != "$pinned" ]]
updated="$(target | jq -c '[.]')"
if audit_target_defect_history "$PWD" "$updated" '{"findings":[],"advisories":[]}'; then exit 1; fi
audit_target_defect_history "$PWD" "$updated" '{"findings":["high: [F1] caller is new. Evidence: caller.txt:1."]}' >/dev/null
# Two assessments start from the same empty history. The second must account for the winner.
pids=()
for id in second third; do
  audit_target_defect_history "$PWD" "$targets" "$(jq -c --arg id "$id" '.target_defects[0].id=$id' <<<"$assessment")" > /dev/null &
  pids+=("$!")
done
successes=0
for pid in "${pids[@]}"; do if wait "$pid"; then successes=$((successes+1)); fi; done
[[ "$successes" == 1 ]]
git config --unset branch.topic.gh-merge-base
if target; then exit 1; fi
printf 'RESULT: target resolution, integration and stale evidence checks passed\n'
