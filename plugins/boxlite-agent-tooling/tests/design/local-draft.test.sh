#!/usr/bin/env bash
# Exercise the real draft, worker, publication and host edit boundaries.
set -euo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
# shellcheck source=fixtures/worker-fixture.sh
source "$plugin/tests/design/fixtures/worker-fixture.sh"
export BOXLITE_HOOK_HOST=codex PATH="$fixture_bin:$PATH"
git init -qb topic "$scratch/repo"
cd "$scratch/repo"
printf 'tracked evidence\n' > source.txt
git add source.txt
git -c core.hooksPath=/dev/null -c user.name=test -c user.email=test@example.invalid commit -qm initial
cli="$plugin/scripts/design-doc.sh"
body="$scratch/body"
printf '## TL;DR\n\nReview locally.\n\n## Scope\n\nKeep the full revision.\n' > "$body"
draft="$(bash "$cli" draft < "$body")"
cmp "$body" "$draft"
[[ "$(bash "$cli" draft < "$body")" == "$draft" ]]
bash "$cli" show | grep -Fq 'Review locally.'
gate() {
  jq -nc --arg cwd "$PWD" --arg path "$1" '{tool_name:"Edit",cwd:$cwd,tool_input:{file_path:$path}}' |
    bash "$plugin/.agents/hooks/preflight-design-doc.sh"
}
gate "$draft"
head -c 128001 /dev/zero > "$draft"
gate "$draft"
if bash "$cli" show; then exit 1; fi
cp "$body" "$draft"
if ln "$draft" "$scratch/alias" 2>/dev/null; then
  if gate "$draft"; then exit 1; fi
  unlink "$scratch/alias"
fi
if ln -s "$draft" "$scratch/linked" 2>/dev/null; then
  if gate "$scratch/linked"; then exit 1; fi
  unlink "$scratch/linked"
fi
if gate source.txt; then exit 1; fi
if jq -nc --arg cwd "$PWD" --arg draft "$draft" '{tool_name:"apply_patch",cwd:$cwd,
  tool_input:{command:("*** Begin Patch\n*** Update File: "+$draft+"\n@@\n+x\n*** Update File: source.txt\n@@\n+y\n*** End Patch")}}' |
  bash "$plugin/.agents/hooks/preflight-design-doc.sh"; then exit 1; fi
url='https://github.com/example/project/issues/1'
export DRAFT_RESPONSE="$scratch/provider.json"
jq -nc --arg url "$url" --rawfile body "$body" '{html_url:$url,body:$body}' > "$DRAFT_RESPONSE"
printf '#!/usr/bin/env bash\ncat "$DRAFT_RESPONSE"\n' > "$fixture_bin/gh"
chmod +x "$fixture_bin/gh"
if bash "$cli" confirm "$url"; then exit 1; fi
snapshot() { bash "$plugin/.agents/hooks/design-worker-state.sh" snapshot "$PWD"; }
worker() {
  jq -nc --arg cwd "$PWD" --arg command "bash \"$cli\" run" '{tool_name:"Bash",cwd:$cwd,tool_input:{command:$command}}' |
    bash "$plugin/.agents/hooks/preflight-design-worker.sh"
}
approve_fixture_disclosure() {
  local diagnostic grant policy="$plugin/.agents/design-worker-policy.json"
  if diagnostic="$(worker 2>&1)"; then return 1; fi
  grant="$(sed -nE 's/.*evidence digest: ([0-9a-f]{64}).*/\1/p' <<<"$diagnostic")"
  [[ "$grant" =~ ^[0-9a-f]{64}$ ]] || { printf '%s\n' "$diagnostic" >&2; return 1; }
  jq --arg grant "$grant" '.draft_disclosures += [$grant]' "$policy" > "$scratch/approved"
  mv "$scratch/approved" "$policy"
}
snapshot | jq -c '{content_sha256:.snapshot.content_sha256,verdict:"PASS",findings:[],advisories:[]}' > "$fixture_bin/result.json"
approve_fixture_disclosure
worker
snapshot | jq -c '{content_sha256:.snapshot.content_sha256,advice:[]}' > "$fixture_bin/result.json"
approve_fixture_disclosure
worker
if gate source.txt; then exit 1; fi
bash "$cli" confirm "$url"
gate source.txt
[[ "$(bash "$cli" check)" == "$url" ]]
printf '\n' >> "$draft"
if gate source.txt; then exit 1; fi
cp "$body" "$draft"
jq -nc --arg url "$url" --arg body "$(cat "$body")" '{html_url:$url,body:$body}' > "$DRAFT_RESPONSE"
if gate source.txt; then exit 1; fi
jq -nc --arg url "$url" --rawfile body "$body" '{html_url:$url,body:$body}' > "$DRAFT_RESPONSE"
gate source.txt
printf 'Local research evidence.\n' | bash "$cli" log
if gate source.txt; then exit 1; fi
if bash "$cli" confirm "$url"; then exit 1; fi
git switch -qc another
if gate "$draft"; then exit 1; fi
printf 'RESULT: local draft review, exact publication and branch checks passed\n'
