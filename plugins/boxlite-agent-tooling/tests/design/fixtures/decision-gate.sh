# shellcheck shell=bash
# shellcheck disable=SC2034 # The sourcing decision suites consume these fixture variables.
# Shared stopped-audit fixture for the live and Desktop decision tests.
scratch="$(mktemp -d)"
scratch="$(cd "$scratch" && pwd -P)"
trap 'rm -rf "$scratch"' EXIT
# shellcheck source=worker-fixture.sh
source "$plugin/tests/design/fixtures/worker-fixture.sh"
mkdir "$scratch/bin"
export DESIGN_REPLY_CLOCK="$scratch/clock" DOC_RESPONSE="$scratch/doc.json"
printf '1000\n' > "$DESIGN_REPLY_CLOCK"
cat > "$scratch/bin/date" <<'SH'
#!/usr/bin/env bash
cat "$DESIGN_REPLY_CLOCK"
SH
cat > "$scratch/bin/gh" <<'SH'
#!/usr/bin/env bash
if [[ -n "${DESIGN_REPLY_SWAP:-}" ]]; then
  count="$(cat "$DESIGN_REPLY_SWAP")"
  printf '%s\n' "$((count+1))" > "$DESIGN_REPLY_SWAP"
  if (( count > 0 )); then
    if (( count == 1 )) && [[ -n "${DESIGN_REPLY_HISTORY:-}" ]]; then
      cp "$DESIGN_REPLY_HISTORY" "$DESIGN_REPLY_AUDIT"
    fi
    cat "$DOC_CHANGED"; exit
  fi
fi
cat "$DOC_RESPONSE"
SH
chmod +x "$scratch/bin/date" "$scratch/bin/gh"
export PATH="$scratch/bin:$PATH" BOXLITE_HOOK_HOST=codex PLUGIN_ROOT="$plugin"
unset GIT_DIR GIT_WORK_TREE GH_HOST GH_REPO CLAUDE_PLUGIN_ROOT
cli="$fixture_cli"
timed="$plugin/scripts/timed-user-prompt.sh"
url=https://github.com/example/project/issues/1
design=$'## TL;DR\n\nBind design decisions to their requests.\n\n## Approach\n\nValidate the question before applying a human choice.'
session='design-reply-session'
pass=0 fail=0 generation=0
check() {
  local label="$1"; shift
  if "$@"; then printf 'PASS %s\n' "$label"; pass=$((pass+1))
  else printf 'FAIL %s\n' "$label"; fail=$((fail+1)); fi
}
json() { jq -e "$@" >/dev/null; }
publish() { jq -nc --arg url "$url" --arg body "$1" '{html_url:$url,body:$body}' > "$DOC_RESPONSE"; }
record_fail() {
  jq -nc --arg digest "$(printf '%s' "$design" | shasum -a 256 | awk '{print $1}')" \
    '{content_sha256:$digest,verdict:"FAIL",findings:["critical: scope: fixture finding"]}' \
    | (cd "$repo" && bash "$cli" verdict) >/dev/null
}
gate() {
  gate_status=0
  jq -nc --arg cwd "$repo" --arg session "$session" \
    '{tool_name:"Edit",cwd:$cwd,session_id:$session,tool_input:{file_path:"source.sh"}}' \
    | (cd "$repo" && bash "$plugin/.agents/hooks/preflight-design-doc.sh") \
      >"$scratch/gate-out" 2>"$scratch/gate-err" || gate_status=$?
  [[ "$gate_status" == 0 || "$gate_status" == 2 ]] || { cat "$scratch/gate-err"; exit 1; }
}
fresh() {
  generation=$((generation+1))
  repo="$scratch/repo-$generation"
  git init -q -b feature "$repo"
  bash "$plugin/tests/design/fixtures/install-tooling.sh" "$repo"
  git -C "$repo" -c core.hooksPath=/dev/null -c user.name=test -c user.email=test@example.invalid \
    commit -qm fixture --allow-empty
  export CLAUDE_PROJECT_DIR="$repo"
  publish "$design"
  (cd "$repo" && bash "$cli" register "$url") >/dev/null
  record_fail; record_fail
  gate
  [[ "$gate_status" == 2 ]] && grep -q 'INCOMPLETE' "$scratch/gate-err" || exit 1
  state="$repo/.agents/state/design-decision-request.json"
  audit="$repo/.git/agent-tooling-design-audit.json"
  id="$(jq -r .id "$state")"
  answer="design-decision: $id Reflect again Recheck the remaining finding after reflection"
}
