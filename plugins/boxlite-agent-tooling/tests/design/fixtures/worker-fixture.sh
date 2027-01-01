# shellcheck shell=bash
# Source after creating scratch. Existing validator/loop suites use a trusted fixture CLI.
# Each submitted fixture judgment still traverses the real owned hook and subprocess.
fixture_source_plugin="$plugin"
scratch="$(cd "$scratch" && pwd -P)"
fixture_bin="$scratch/owned-worker-bin"
mkdir -p "$fixture_bin"
cp -R "$plugin" "$scratch/owned-plugin"
plugin="$scratch/owned-plugin"
cat "$plugin/tests/design/fixtures/public-response.py" >> "$plugin/scripts/design-worker-broker.py"
cp "$fixture_source_plugin/tests/design/fixtures/owned-worker.py" "$fixture_bin/worker"
chmod +x "$fixture_bin/worker"
printf '#!/bin/sh\nexit 22\n' > "$fixture_bin/curl"
chmod +x "$fixture_bin/curl"
jq -nc --arg worker "$fixture_bin/worker" --arg curl "$fixture_bin/curl" \
  '{versions:{codex:["0.162.1"],claude:["2.1.322"]},models:{codex:"fixture",claude:"fixture"},
    executables:{codex:$worker,claude:$worker,curl:$curl}}' > "$plugin/.agents/design-worker-policy.json"
fixture_cli="$scratch/owned-fixture-cli.sh"
cat > "$fixture_cli" <<'SH'
#!/usr/bin/env bash
set -uo pipefail
if [[ "${1:-}" != verdict && "${1:-}" != advice ]]; then
  exec bash "$DESIGN_FIXTURE_PLUGIN/scripts/design-doc.sh" "$@"
fi
input="$(cat)"
run() {
  jq -nc --arg cwd "$PWD" --arg command "bash \"$DESIGN_FIXTURE_PLUGIN/scripts/design-doc.sh\" run" \
    '{tool_name:"Bash",cwd:$cwd,tool_input:{command:$command}}' |
    BOXLITE_HOOK_HOST=codex bash "$DESIGN_FIXTURE_PLUGIN/.agents/hooks/preflight-design-worker.sh"
}
if [[ "$1" == verdict ]]; then
  directory="$(git rev-parse --absolute-git-dir)"
  if [[ -f "$directory/agent-tooling-design-audit.json" ]]; then
    task="$(jq -r '.worker_provenance.task_id // ""' "$directory/agent-tooling-design-audit.json")"
    advised=''
    [[ ! -f "$directory/agent-tooling-design-advice.json" ]] || \
      advised="$(jq -r '.worker_provenance.verdict_task_id // ""' "$directory/agent-tooling-design-advice.json")"
    previous="$(jq -r .content_sha256 "$directory/agent-tooling-design-audit.json")"
    requested="$(jq -r .content_sha256 <<<"$input" 2>/dev/null)" || requested=''
    previous_url="$(jq -r .url "$directory/agent-tooling-design-audit.json")"
    current_url="$(jq -r .url "$directory/agent-tooling-design-doc.json")"
    if [[ -n "$task" && "$task" != "$advised" && "$previous" == "$requested" && "$previous_url" == "$current_url" ]]; then
      jq -c '{content_sha256,advice:[]}' "$directory/agent-tooling-design-audit.json" > "$DESIGN_FIXTURE_BIN/result.json"
      run >/dev/null || exit 1
    fi
  fi
else
  # Revoke previous advice so this fixture judgment receives a fresh advisor assignment.
  directory="$(git rev-parse --absolute-git-dir)"
  rm -f "$directory/agent-tooling-design-advice.json"
fi
printf '%s\n' "$input" > "$DESIGN_FIXTURE_BIN/result.json"
run || exit 1
SH
chmod +x "$fixture_cli"
export DESIGN_FIXTURE_PLUGIN="$plugin" DESIGN_FIXTURE_BIN="$fixture_bin"

seed_legacy_high() {
  local state="$scratch/repo/.git/agent-tooling-design-audit.json"
  jq -e -L "$plugin/.agents/lib" -f "$plugin/tests/design/fixtures/legacy-high.jq" "$state" \
    > "$scratch/legacy.json" && mv "$scratch/legacy.json" "$state" || exit 1
}
