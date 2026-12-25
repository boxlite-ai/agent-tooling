#!/usr/bin/env bash
# Tests for scripts/sync-guidance.sh and the canonical guidance document itself.
#
# The document lint runs here (not in host-parity) because it is host-agnostic:
# the canonical text must stay DOMAIN-NEUTRAL — a consumer-repo detail that leaks
# in gets distributed to every consumer — and must stay small enough that the
# always-loaded block cannot degrade instruction adherence.
#
# The script tests are hermetic: consumers are throwaway Git repositories under
# mktemp, and "the canonical text changed upstream" is simulated with a scratch
# copy of the whole plugin whose guidance file is edited — the copy's own
# sync-guidance.sh then behaves as a newer tooling revision would.
#
# Run with:  bash plugins/boxlite-agent-tooling/tests/scripts/sync-guidance.test.sh
set -uo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
SYNC="$PLUGIN_ROOT/scripts/sync-guidance.sh"
TMP="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf -- "$TMP"' EXIT

# shellcheck source=../lib/assert.sh
source "$PLUGIN_ROOT/tests/lib/assert.sh"
check_eq() {
  local desc="$1" got="$2" want="$3"
  if [[ "$got" == "$want" ]]; then ok "$desc"; else bad "$desc (got=$got want=$want)"; fi
}

# Every invocation scrubs the two behavior-changing env vars so a caller's shell
# cannot skew a test.
run_sync() {  # $1 = sync-guidance.sh path, rest = args
  local script="$1"; shift
  env -u AGENT_TOOLING_SYNC_ACTIVE -u AGENT_TOOLING_GUIDANCE_FORCE bash "$script" "$@"
}

mkrepo() {  # $1 = directory
  git init -q "$1"
  git -C "$1" config user.email t@t.test
  git -C "$1" config user.name tester
}

marker_sha() { head -n1 "$1" | sed -E 's/.* sha256=([0-9a-f]{12}) -->$/\1/'; }
canon_sha12() { shasum -a 256 "$1" | awk '{print substr($1, 1, 12)}'; }
# The guidance between the markers, without the blank separator line on each side.
block_content() {
  awk '/^<!-- agent-tooling:guidance:begin / { getline; body=1; next }
       /^<!-- agent-tooling:guidance:end -->$/ { exit }
       body { if (n++) print held; held = $0 }
       END { if (held != "") print held }' "$1"
}

# Lint the delivered workflow, including its skill reference.
R="$TMP/lint"; mkrepo "$R"
run_sync "$SYNC" "$R" >/dev/null 2> "$TMP/err"
check_eq "canonical guidance renders" "$?" 0
CANON="$TMP/rendered-workflow.md"
block_content "$R/AGENTS.md" > "$CANON"

# No hook prints these handoffs after an overrule or when watching is off, so the workflow must.
for handoff in 'overruled design starts coding' 'is committed and pushed' 'a push gets a draft PR'; do
  grep -Fq "$handoff" "$CANON" && ok "canonical hands off: $handoff" || bad "canonical hands off: $handoff"
done

echo "## The canonical document is small and domain-neutral"
lines="$(wc -l < "$CANON" | tr -d ' ')"
[[ "$lines" -le 150 ]] && ok "canonical stays within the 150-line budget ($lines)" \
                       || bad "canonical exceeds the 150-line budget ($lines)"
# The repository-specific preface is eager context too, but deliberately lives
# outside the frozen canonical block. Keep its separate budget here so adding a local
# release rule cannot quietly undo the context reduction guarded below.
REPO_INSTRUCTIONS="$PLUGIN_ROOT/../../AGENTS.md"
preface="$(awk '/^<!-- agent-tooling:guidance:begin / { exit } { print }' \
  "$REPO_INSTRUCTIONS")"
preface_bytes="$(LC_ALL=C printf '%s' "$preface" | wc -c | tr -d ' ')"
preface_words="$(printf '%s' "$preface" | wc -w | tr -d ' ')"
if (( preface_bytes <= 2048 && preface_words <= 250 )); then
  ok "repository preface stays within its eager-context budget (${preface_words}w/${preface_bytes}b)"
else
  bad "repository preface exceeds 250 words or 2048 bytes (${preface_words}w/${preface_bytes}b)"
fi
# Line 1 is the managed-by notice and legitimately names the tooling repo; every
# other line must be free of repo-, path-, and toolchain-specific residue.
# Shared skill identifiers and the upstream issue destination apply to every consumer.
# shellcheck disable=SC2016 # Match literal Markdown backticks.
leaks="$(tail -n +2 "$CANON" | sed -e 's/`boxlite-writing`//g' -e 's/`boxlite-clean-code`//g' -e 's/`boxlite-frontend-engineering`//g' -e 's/`boxlite-design-doc`//g' -e 's/`boxlite-research`//g' -e 's/`boxlite-pr-preparation`//g' -e 's|(https://github\.com/boxlite-ai/agent-tooling/issues)||g' | grep -inE 'boxlite|imagemanager|jailer' || true)"
[[ -z "$leaks" ]] && ok "no domain names leak past the notice line" \
                  || bad "domain names leak past the notice line: $leaks"
leaks="$(tail -n +2 "$CANON" | grep -nE '\]\(\./|/codex:|src/|`make [a-z]' || true)"
[[ -z "$leaks" ]] && ok "no repo-relative links or repo commands leak" \
                  || bad "repo-relative links or repo commands leak: $leaks"
grep -q 'agent-tooling:guidance:' "$CANON" \
  && bad "canonical must not contain its own marker string" \
  || ok "canonical does not contain its own marker string"

# Pin workflow-owned rules and the route to shared coding guidance. Coding
# principles live in the skill; requiring them inline would recreate duplication.
require_semantic_rule() { # description, same-line ERE
  local description="$1" pattern="$2"
  if grep -Ei "$pattern" "$CANON" >/dev/null 2>&1; then
    ok "$description"
  else
    bad "$description"
  fi
}
require_semantic_rule "guidance pins source-first understanding" \
  'README/CONTRIBUTING.*actual source before editing'
require_semantic_rule "guidance pins focused scope" \
  'Stay inside the ask: do and discuss only what the request needs'
require_semantic_rule "agents keep temporary files out of ignored and visible repository paths" \
  'Never create temporary files in the repository.*ignored.*private.*outside the repository'
require_semantic_rule "investigations and review images stay out of commits, even under docs" \
  'Never create, stage, or commit.*investigation Markdown.*before/after screenshots.*docs/'
require_semantic_rule "assigned audits run without disclosure prompts" \
  'design, commit and push reviews.*without.*disclosure.*prompt'
require_semantic_rule "other recipients still need disclosure authority" \
  'Public artifacts and other delegates.*public evidence or disclosure approval.*exact content and destination'
require_semantic_rule "a typed gate choice can cover its revisions" \
  'Edits invalidate approval, except revisions a typed gate choice covers as its message states'
require_semantic_rule "every consumer must file tooling issues upstream" \
  '^MANDATORY: File all agent-tooling issues from any consumer in \[upstream GitHub Issues\]\(https://github\.com/boxlite-ai/agent-tooling/issues\)\.$'
require_semantic_rule "guidance delegates coding decisions to the shared skill" \
  'Apply the .*boxlite-clean-code.* skill for design, implementation, refactoring, and maintainability review'
# shellcheck disable=SC2016 # Match the generated Markdown literally.
if [[ "$(grep -E 'boxlite-research|question-research\.sh|Recommendation —' "$CANON")" == \
      '- Apply the `boxlite-research` skill before asking decision questions.' ]]; then
  ok "decision research uses one skill reference"
else
  bad "keep the research command and response format out of consumer guidance"
fi
if [[ -r "$PLUGIN_ROOT/.agents/skills/boxlite-clean-code/SKILL.md" ]]; then
  ok "referenced coding skill ships with the workflow"
else
  bad "referenced coding skill is missing"
fi
require_semantic_rule "guidance pins input validation and shell safety" \
  'Never commit secrets.*Validate before.*avoid shell execution with untrusted input'
require_semantic_rule "guidance pins full-revert red proof" \
  'revert .*every.* production change.*only the test remains'
require_semantic_rule "guidance constrains test-only compatibility adapters" \
  'test-only compatibility adapter.*must not implement the fix.*alter the defect check.*become the failure signal'
require_semantic_rule "guidance pins production-boundary tests" \
  'data must come from production code under test'
require_semantic_rule "guidance classifies proof per behavioral claim" \
  'Classify each behavioral claim.*base contract'
require_semantic_rule "new wrappers do not exempt fixes to existing behavior" \
  'fixes to existing behavior.*new APIs/wrappers'
require_semantic_rule "unchanged correct dependencies keep a new entry point in new-contract proof" \
  'new entry points.*unchanged, correct dependencies.*new.contract proof'
require_semantic_rule "new contracts need evidence of no equivalent prior contract" \
  'wholly new contracts.*base/source.*no equivalent prior contract'
require_semantic_rule "new contracts test the implemented path and explain applicability" \
  'positive, negative, and boundary tests.*implementation.*not applicable.*reason'
require_semantic_rule "new security APIs exercise real allowed and denied boundaries" \
  'new security APIs.*allowed/denied.*real security boundar'
require_semantic_rule "missing APIs and setup failures do not reproduce defects" \
  'Missing APIs.*compilation errors.*setup errors.*never reproduce a defect'
require_semantic_rule "mixed changes apply both proof standards per claim" \
  'Mixed changes.*both.*per claim'

echo
echo "## A repository with no instructions files gets the canonical layout"
R="$TMP/fresh"; mkrepo "$R"
run_sync "$SYNC" "$R" > "$TMP/out" 2> "$TMP/err"
check_eq "sync succeeds" "$?" 0
[[ -f "$R/AGENTS.md" ]] && ok "creates AGENTS.md" || bad "creates AGENTS.md"
head -n1 "$R/AGENTS.md" | grep -qE '^<!-- agent-tooling:guidance:begin rev=[^ ]+ sha256=[0-9a-f]{12} -->$' \
  && ok "begin marker is well-formed" || bad "begin marker is well-formed"
check_eq "marker records the canonical content hash" "$(marker_sha "$R/AGENTS.md")" "$(canon_sha12 "$CANON")"
tail -n1 "$R/AGENTS.md" | grep -qxF '<!-- agent-tooling:guidance:end -->' \
  && ok "end marker closes the file" || bad "end marker closes the file"
check_eq "creates the CLAUDE.md bridge" "$(head -n1 "$R/CLAUDE.md" 2>/dev/null)" "@AGENTS.md"
run_sync "$SYNC" --check "$R" > "$TMP/out" 2> "$TMP/err"
check_eq "check passes on the fresh layout" "$?" 0
[[ ! -s "$TMP/err" ]] && ok "check is silent when healthy" || bad "check is silent when healthy"
printf '\nUse plan mode for risky changes.\n' >> "$R/CLAUDE.md"
run_sync "$SYNC" --check "$R" >/dev/null 2>&1
check_eq "an annotated bridge stays exempt" "$?" 0
run_sync "$SYNC" "$R" >/dev/null 2>&1
check_eq "one block despite the bridge annotation" "$(grep -c '^<!-- agent-tooling:guidance:begin ' "$R/CLAUDE.md" || true)" 0

echo
echo "## The rendered block composes with Markdown formatters"
# The canonical being formatter-clean is not enough: a formatter judges the
# COMPOSITION, and an HTML comment butted against the following block is a
# formatting error. Consumers whose formatter covers root markdown fail CI on it.
check_eq "a blank line follows the begin marker" \
  "$(awk '/^<!-- agent-tooling:guidance:begin /{getline; print ($0 == "" ? "yes" : "no"); exit}' "$R/AGENTS.md")" "yes"
# The end marker needs one too: when the guidance ends with a list item, a marker
# on the next line is read as part of that item, and a formatter reports it.
check_eq "a blank line precedes the end marker" \
  "$(awk '/^<!-- agent-tooling:guidance:end -->$/{print (prev == "" ? "blank" : "text"); exit} {prev = $0}' "$R/AGENTS.md")" "blank"
# Layout drift must be repairable even though the content already matches —
# otherwise byte-stability would freeze every block ever written in the old shape.
OLD="$TMP/old-layout"; mkrepo "$OLD"
run_sync "$SYNC" "$OLD" >/dev/null 2>&1
awk '/^<!-- agent-tooling:guidance:begin /{print; getline; next} {print}' "$OLD/AGENTS.md" > "$OLD/tmp" && mv "$OLD/tmp" "$OLD/AGENTS.md"
check_eq "the old layout is detectably different" \
  "$(awk '/^<!-- agent-tooling:guidance:begin /{getline; print ($0 == "" ? "yes" : "no"); exit}' "$OLD/AGENTS.md")" "no"
run_sync "$SYNC" --check "$OLD" >/dev/null 2>&1
check_eq "check does not call an old layout hand-edited" "$?" 0
run_sync "$SYNC" "$OLD" > "$TMP/out" 2>&1
check_eq "sync repairs the layout" \
  "$(awk '/^<!-- agent-tooling:guidance:begin /{getline; print ($0 == "" ? "yes" : "no"); exit}' "$OLD/AGENTS.md")" "yes"
run_sync "$SYNC" --check "$OLD" >/dev/null 2> "$TMP/err"
check_eq "the repaired block checks clean" "$?" 0
[[ ! -s "$TMP/err" ]] && ok "and silently" || bad "and silently"
# A block written before the end marker had its blank line is repaired the same way.
OLD_END="$TMP/old-end-layout"; mkrepo "$OLD_END"
run_sync "$SYNC" "$OLD_END" >/dev/null 2>&1
awk '{line[NR] = $0} END {for (i = 1; i <= NR; i++) if (!(line[i] == "" && line[i + 1] == "<!-- agent-tooling:guidance:end -->")) print line[i]}' \
  "$OLD_END/AGENTS.md" > "$OLD_END/tmp" && mv "$OLD_END/tmp" "$OLD_END/AGENTS.md"
check_eq "the old end layout is detectably different" \
  "$(awk '/^<!-- agent-tooling:guidance:end -->$/{print (prev == "" ? "blank" : "text"); exit} {prev = $0}' "$OLD_END/AGENTS.md")" "text"
run_sync "$SYNC" --check "$OLD_END" >/dev/null 2>&1
check_eq "check does not call an old end layout hand-edited" "$?" 0
run_sync "$SYNC" "$OLD_END" >/dev/null 2>&1
check_eq "sync repairs the end layout" \
  "$(awk '/^<!-- agent-tooling:guidance:end -->$/{print (prev == "" ? "blank" : "text"); exit} {prev = $0}' "$OLD_END/AGENTS.md")" "blank"

echo
echo "## Re-running is a byte-stable no-op"
cp "$R/AGENTS.md" "$TMP/snap"
run_sync "$SYNC" "$R" > "$TMP/out" 2>/dev/null
check_eq "second sync succeeds" "$?" 0
cmp -s "$R/AGENTS.md" "$TMP/snap" && ok "file bytes are unchanged" || bad "file bytes are unchanged"
grep -q 'up to date' "$TMP/out" && ok "reports up to date" || bad "reports up to date"

echo
echo "## Appending preserves the consumer's own content"
R="$TMP/append"; mkrepo "$R"
printf '# My Project\n\ndomain knowledge\nno trailing newline' > "$R/AGENTS.md"
run_sync "$SYNC" "$R" >/dev/null 2>&1
check_eq "sync succeeds" "$?" 0
head -n1 "$R/AGENTS.md" | grep -qx '# My Project' && ok "consumer content stays first" \
                                                  || bad "consumer content stays first"
grep -q 'no trailing newline' "$R/AGENTS.md" && ok "unterminated last line survives" \
                                             || bad "unterminated last line survives"
check_eq "exactly one block" "$(grep -c '^<!-- agent-tooling:guidance:begin ' "$R/AGENTS.md")" 1
run_sync "$SYNC" --check "$R" >/dev/null 2>&1
check_eq "check passes after append" "$?" 0
# Exactly one blank line before the marker, however many the file ended with: a
# strip-and-resplice cycle otherwise stacks one more each time, and the block is
# never rewritten once current, so the padding would ship to consumers.
check_eq "one blank line separates content from the block" \
  "$(awk '/^<!-- agent-tooling:guidance:begin /{print blank; exit} /^[[:space:]]*$/{blank++; next} {blank=0}' "$R/AGENTS.md")" 1
R="$TMP/padded"; mkrepo "$R"
printf '# Padded\n\ncontent\n\n\n\n' > "$R/AGENTS.md"
run_sync "$SYNC" "$R" >/dev/null 2>&1
check_eq "trailing blank lines collapse to one" \
  "$(awk '/^<!-- agent-tooling:guidance:begin /{print blank; exit} /^[[:space:]]*$/{blank++; next} {blank=0}' "$R/AGENTS.md")" 1
check_eq "padded file keeps its content" "$(grep -c '^content$' "$R/AGENTS.md")" 1

echo
echo "## Symlinked names collapse to one physical splice"
R="$TMP/symlink"; mkrepo "$R"
printf '# Real file\n' > "$R/CLAUDE.md"
ln -s CLAUDE.md "$R/AGENTS.md"
run_sync "$SYNC" "$R" >/dev/null 2>&1
check_eq "sync succeeds" "$?" 0
check_eq "one block despite two names" "$(grep -c '^<!-- agent-tooling:guidance:begin ' "$R/CLAUDE.md")" 1
[[ -L "$R/AGENTS.md" ]] && ok "the symlink survives the splice" || bad "the symlink survives the splice"

echo
echo "## Two independent regular files are both managed"
R="$TMP/both"; mkrepo "$R"
printf '# A\n' > "$R/AGENTS.md"
printf '# C\n' > "$R/CLAUDE.md"
run_sync "$SYNC" "$R" >/dev/null 2>&1
check_eq "sync succeeds" "$?" 0
check_eq "AGENTS.md gets the block" "$(grep -c '^<!-- agent-tooling:guidance:begin ' "$R/AGENTS.md")" 1
check_eq "CLAUDE.md gets the block" "$(grep -c '^<!-- agent-tooling:guidance:begin ' "$R/CLAUDE.md")" 1

echo
echo "## A newer canonical text replaces the block and flags staleness"
# The scratch plugin copy stands in for a newer adopted tooling revision.
PLUGIN2="$TMP/plugin2"
cp -R "$PLUGIN_ROOT" "$PLUGIN2"
printf -- '- Extra shared rule for this test.\n' >> "$PLUGIN2/guidance/workflow.md"
R="$TMP/stale"; mkrepo "$R"
run_sync "$SYNC" "$R" >/dev/null 2>&1
git -C "$R" add -A && git -C "$R" commit -qm base
run_sync "$SYNC" --check "$R" >/dev/null 2>&1
check_eq "current revision checks clean" "$?" 0
run_sync "$PLUGIN2/scripts/sync-guidance.sh" --check "$R" >/dev/null 2> "$TMP/err"
check_eq "newer revision's check still exits 0" "$?" 0
grep -q 'behind the adopted tooling revision' "$TMP/err" && ok "newer revision warns stale" \
                                                        || bad "newer revision warns stale"
run_sync "$PLUGIN2/scripts/sync-guidance.sh" --check-current "$R" >/dev/null 2> "$TMP/err"
check_eq "repository check rejects stale guidance" "$?" 1
run_sync "$PLUGIN2/scripts/sync-guidance.sh" "$R" > "$TMP/out" 2>/dev/null
check_eq "newer revision splices" "$?" 0
run_sync "$PLUGIN2/scripts/sync-guidance.sh" --check-current "$R" >/dev/null 2> "$TMP/err"
check_eq "repository check accepts current guidance" "$?" 0
grep -q 'Extra shared rule for this test' "$R/AGENTS.md" && ok "block carries the new text" \
                                                         || bad "block carries the new text"
block_content "$R/AGENTS.md" > "$TMP/rendered-new.md"
check_eq "marker hash follows the delivered content" "$(marker_sha "$R/AGENTS.md")" "$(canon_sha12 "$TMP/rendered-new.md")"
run_sync "$SYNC" --check "$R" >/dev/null 2> "$TMP/err"
check_eq "old revision now sees it as stale, not broken" "$?" 0
grep -q 'behind the adopted tooling revision' "$TMP/err" && ok "staleness is symmetric" \
                                                         || bad "staleness is symmetric"

echo
echo "## Workflow guidance references the skill without loading its contents"
WRITING_PLUGIN="$TMP/writing-plugin"
cp -R "$PLUGIN_ROOT" "$WRITING_PLUGIN"
R="$TMP/shared-writing"; mkrepo "$R"
writing_file="$WRITING_PLUGIN/.agents/skills/boxlite-writing/SKILL.md"
printf 'Unique writing policy marker.\n' > "$writing_file"
run_sync "$WRITING_PLUGIN/scripts/sync-guidance.sh" "$R" >/dev/null 2> "$TMP/err"
check_eq "skill-reference sync succeeds" "$?" 0
if grep -qF 'boxlite-writing' "$R/AGENTS.md" \
   && ! grep -qF 'Unique writing policy marker.' "$R/AGENTS.md"; then
  ok "consumer instructions name the skill without copying its rules"
else
  bad "consumer instructions name the skill without copying its rules"
fi
cp "$R/AGENTS.md" "$TMP/writing-snapshot"
for change in changed empty unresolved missing; do
  case "$change" in
    changed) printf 'Changed writing policy.\n' > "$writing_file" ;;
    empty) printf ' \n' > "$writing_file" ;;
    unresolved) printf '{{missing_value}}\n' > "$writing_file" ;;
    missing) rm -f "$writing_file" ;;
  esac
  run_sync "$WRITING_PLUGIN/scripts/sync-guidance.sh" "$R" > "$TMP/out" 2> "$TMP/err"
  status=$?
  if [[ "$status" == 0 ]] && cmp -s "$R/AGENTS.md" "$TMP/writing-snapshot"; then
    ok "$change skill does not affect workflow synchronization"
  else
    bad "$change skill does not affect workflow synchronization (exit=$status)"
  fi
done

echo
echo "## Uncommitted consumer edits are never entangled with a splice"
R="$TMP/stale"
git -C "$R" add -A && git -C "$R" commit -qm adopt-plugin2
printf 'domain note\n' >> "$R/AGENTS.md"   # tracked file, now dirty, outside the block
printf -- '- Second extra rule.\n' >> "$PLUGIN2/guidance/workflow.md"
cp "$R/AGENTS.md" "$TMP/snap"
run_sync "$PLUGIN2/scripts/sync-guidance.sh" "$R" >/dev/null 2> "$TMP/err"
check_eq "sync with a dirty target still exits 0" "$?" 0
grep -q 'uncommitted changes' "$TMP/err" && ok "explains the skip" || bad "explains the skip"
cmp -s "$R/AGENTS.md" "$TMP/snap" && ok "dirty file is untouched" || bad "dirty file is untouched"
git -C "$R" add -A && git -C "$R" commit -qm note
run_sync "$PLUGIN2/scripts/sync-guidance.sh" "$R" >/dev/null 2>&1
check_eq "sync proceeds once committed" "$?" 0
grep -q 'domain note' "$R/AGENTS.md" && ok "consumer edit survives the splice" \
                                     || bad "consumer edit survives the splice"
grep -q 'Second extra rule' "$R/AGENTS.md" && ok "block advanced under the edit" \
                                           || bad "block advanced under the edit"

echo
echo "## Splicing never tightens a file's permissions"
# mktemp is 0600 and mv carries that mode onto the destination, so an unguarded
# splice turns a committed, readable instructions file owner-only — invisible to
# git, which records only the exec bit, but not to other uids on a CI runner or in
# a container. Every write path is covered: replace, append, and both creations.
mode_of() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null; }
default_mode="$(printf '%o' "$(( 0666 & ~0$(umask) ))")"
R="$TMP/modes"; mkrepo "$R"
printf '# Perms\n' > "$R/AGENTS.md"
chmod 644 "$R/AGENTS.md"
run_sync "$SYNC" "$R" >/dev/null 2>&1
check_eq "append preserves the existing mode" "$(mode_of "$R/AGENTS.md")" "644"
check_eq "a created bridge uses the umask default" "$(mode_of "$R/CLAUDE.md")" "$default_mode"
chmod 640 "$R/AGENTS.md"
run_sync "$PLUGIN2/scripts/sync-guidance.sh" "$R" >/dev/null 2>&1
check_eq "replace preserves a non-default mode" "$(mode_of "$R/AGENTS.md")" "640"
R="$TMP/modes-fresh"; mkrepo "$R"
run_sync "$SYNC" "$R" >/dev/null 2>&1
check_eq "a created AGENTS.md uses the umask default" "$(mode_of "$R/AGENTS.md")" "$default_mode"

# Both mode operations must fail the splice rather than fall through to mv,
# which would hand the destination mktemp's 0600 — the defect being fixed. The
# stubs shadow one command each on PATH; everything else still resolves.
stub_dir() {  # $1 = command to break, prints a PATH prefix directory
  local d="$TMP/stub-$1"
  mkdir -p "$d"
  printf '#!/bin/sh\nexit 1\n' > "$d/$1"
  chmod +x "$d/$1"
  printf '%s' "$d"
}
R="$TMP/modes-fail"; mkrepo "$R"
printf '# Fail\n' > "$R/AGENTS.md"
chmod 644 "$R/AGENTS.md"
PATH="$(stub_dir stat):$PATH" run_sync "$SYNC" "$R" >/dev/null 2> "$TMP/err"
check_eq "unreadable mode aborts the splice" "$?" 1
grep -q 'cannot read the mode' "$TMP/err" && ok "names the unreadable mode" || bad "names the unreadable mode"
check_eq "the destination is left untouched" "$(mode_of "$R/AGENTS.md")" "644"
check_eq "no block was written" "$(grep -c '^<!-- agent-tooling:guidance:begin ' "$R/AGENTS.md")" 0
PATH="$(stub_dir chmod):$PATH" run_sync "$SYNC" "$R" >/dev/null 2> "$TMP/err"
check_eq "a failed chmod aborts the splice" "$?" 1
grep -q 'cannot set mode' "$TMP/err" && ok "names the failed chmod" || bad "names the failed chmod"
check_eq "still no block written" "$(grep -c '^<!-- agent-tooling:guidance:begin ' "$R/AGENTS.md")" 0

echo
echo "## A splice from a modified canonical says so in the stamp"
# The stamp is only useful if the revision's sources reproduce the block.
# Splicing from a working tree whose canonical is modified would name a
# revision that never held the text — the exact way a misleading stamp reached a
# consumer during the first rollout.
PLUGIN3="$TMP/plugin3"
cp -R "$PLUGIN_ROOT" "$PLUGIN3"
git init -q "$PLUGIN3"
git -C "$PLUGIN3" config user.email t@t.test
git -C "$PLUGIN3" config user.name tester
git -C "$PLUGIN3" add -A
git -C "$PLUGIN3" commit -qm plugin
R="$TMP/dirty-canon"; mkrepo "$R"
printf -- '- Uncommitted rule.\n' >> "$PLUGIN3/guidance/workflow.md"
run_sync "$PLUGIN3/scripts/sync-guidance.sh" "$R" >/dev/null 2> "$TMP/err"
check_eq "sync from a modified canonical succeeds" "$?" 0
grep -q 'canonical guidance is modified' "$TMP/err" && ok "warns about the modified canonical" \
                                                    || bad "warns about the modified canonical"
head -1 "$R/AGENTS.md" | grep -q -- '-dirty sha256=' && ok "stamp is marked -dirty" \
                                                     || bad "stamp is marked -dirty"
run_sync "$PLUGIN3/scripts/sync-guidance.sh" --check "$R" >/dev/null 2>&1
check_eq "a -dirty stamp still parses as a valid block" "$?" 0
git -C "$PLUGIN3" add -A && git -C "$PLUGIN3" commit -qm canon
run_sync "$PLUGIN3/scripts/sync-guidance.sh" "$R" >/dev/null 2> "$TMP/err"
head -1 "$R/AGENTS.md" | grep -q -- '-dirty' && bad "a clean re-splice drops the suffix" \
                                             || ok "a clean re-splice drops the suffix"
printf '\nShared writing changed.\n' >> "$PLUGIN3/.agents/skills/boxlite-writing/SKILL.md"
cp "$R/AGENTS.md" "$TMP/clean-guidance"
run_sync "$PLUGIN3/scripts/sync-guidance.sh" "$R" >/dev/null 2> "$TMP/err"
if cmp -s "$R/AGENTS.md" "$TMP/clean-guidance" \
   && ! grep -q 'canonical guidance is modified' "$TMP/err"; then
  ok "a skill-only edit leaves the workflow stamp unchanged"
else
  bad "a skill-only edit leaves the workflow stamp unchanged"
fi

echo
echo "## A hand-edited block fails closed until forced"
R="$TMP/tamper"; mkrepo "$R"
run_sync "$SYNC" "$R" >/dev/null 2>&1
awk '{print} /^<!-- agent-tooling:guidance:begin /{print "TAMPERED"}' "$R/AGENTS.md" > "$R/AGENTS.md.new"
mv "$R/AGENTS.md.new" "$R/AGENTS.md"
run_sync "$SYNC" --check "$R" >/dev/null 2> "$TMP/err"
check_eq "check rejects the tamper" "$?" 1
grep -q 'edited by hand' "$TMP/err" && ok "check names the hand edit" || bad "check names the hand edit"
run_sync "$SYNC" "$R" >/dev/null 2> "$TMP/err"
check_eq "sync refuses to overwrite the tamper" "$?" 1
grep -q 'TAMPERED' "$R/AGENTS.md" && ok "tampered content is preserved for inspection" \
                                  || bad "tampered content is preserved for inspection"
run_sync "$SYNC" --force "$R" >/dev/null 2>&1
check_eq "--force restores the block" "$?" 0
run_sync "$SYNC" --check "$R" >/dev/null 2>&1
check_eq "check passes after the restore" "$?" 0
awk '{print} /^<!-- agent-tooling:guidance:begin /{print "TAMPERED"}' "$R/AGENTS.md" > "$R/AGENTS.md.new"
mv "$R/AGENTS.md.new" "$R/AGENTS.md"
env -u AGENT_TOOLING_SYNC_ACTIVE AGENT_TOOLING_GUIDANCE_FORCE=1 bash "$SYNC" "$R" >/dev/null 2>&1
check_eq "AGENT_TOOLING_GUIDANCE_FORCE=1 reaches force through install.sh" "$?" 0
run_sync "$SYNC" --check "$R" >/dev/null 2>&1
check_eq "env-forced restore checks clean" "$?" 0

echo
echo "## Malformed markers fail closed in both modes"
grep -vxF '<!-- agent-tooling:guidance:end -->' "$R/AGENTS.md" > "$R/AGENTS.md.new"
mv "$R/AGENTS.md.new" "$R/AGENTS.md"
run_sync "$SYNC" --check "$R" >/dev/null 2> "$TMP/err"
check_eq "check rejects a missing end marker" "$?" 1
grep -q 'malformed' "$TMP/err" && ok "check names the malformed markers" || bad "check names the malformed markers"
run_sync "$SYNC" "$R" >/dev/null 2>&1
check_eq "sync refuses a malformed block" "$?" 1

echo
echo "## Lifecycle installs defer; explicit checks still run"
R="$TMP/deferred"; mkrepo "$R"
AGENT_TOOLING_SYNC_ACTIVE=1 bash "$SYNC" "$R" >/dev/null 2> "$TMP/err"
check_eq "deferred sync exits 0" "$?" 0
grep -q 'deferred' "$TMP/err" && ok "says it deferred" || bad "says it deferred"
[[ ! -e "$R/AGENTS.md" && ! -e "$R/CLAUDE.md" ]] && ok "background path created nothing" \
                                                 || bad "background path created nothing"
R="$TMP/fresh"
AGENT_TOOLING_SYNC_ACTIVE=1 bash "$SYNC" --check "$R" >/dev/null 2>&1
check_eq "check ignores the lifecycle flag" "$?" 0

echo
echo "## Unmanageable layouts fail closed"
R="$TMP/outside"; mkrepo "$R"
printf 'external\n' > "$TMP/external.md"
ln -s "$TMP/external.md" "$R/CLAUDE.md"
run_sync "$SYNC" "$R" >/dev/null 2> "$TMP/err"
check_eq "sync refuses an outside-repo target" "$?" 1
grep -q 'no manageable instructions file' "$TMP/err" && ok "names the unmanageable layout" \
                                                    || bad "names the unmanageable layout"
check_eq "the outside file is untouched" "$(cat "$TMP/external.md")" "external"
R="$TMP/none"; mkrepo "$R"
run_sync "$SYNC" --check "$R" >/dev/null 2> "$TMP/err"
check_eq "check fails when no file carries the block" "$?" 1
grep -q 'install.sh' "$TMP/err" && ok "points at the installer" || bad "points at the installer"

assert_result
