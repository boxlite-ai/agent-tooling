#!/usr/bin/env bash
# Drive the installed command shapes, including Copilot's PascalCase event.
set -uo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../lib/assert.sh
source "$plugin/tests/lib/assert.sh"
scratch="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$scratch"' EXIT
export PLUGIN_ROOT="$plugin" CLAUDE_PLUGIN_ROOT="$plugin"

invoke() {
  bash -c "$command" <<<"$1" 2>"$scratch/stderr"
}

silent() {
  local output
  if output="$(invoke "$2")" && [[ -z "$output" ]]; then
    ok "$1"
  else
    bad "$1"
  fi
}

expected=''
for manifest in hooks codex-hooks generic-hooks; do
  if ! command="$(jq -er '[.hooks.SessionStart[]?.hooks[]] |
      select(length == 1 and .[0].timeout > 0 and .[0].timeout <= 5) | .[0].command' \
      "$plugin/hooks/$manifest.json")"; then
    bad "$manifest registers one bounded startup hook"
    continue
  fi
  for source in startup new clear; do
    payload="$(jq -nc --arg source "$source" \
      '{hook_event_name:"SessionStart",source:$source,initial_prompt:"PRIVATE_INPUT"}')"
    if ! response="$(invoke "$payload")" || [[ -s "$scratch/stderr" ]]; then
      bad "$manifest handles $source quietly"
      continue
    fi
    if ! reminder="$(jq -ser --arg host "$manifest" '
        select(length == 1) | .[0] |
        if $host == "generic-hooks" then select(keys == ["additionalContext"])
        else select(keys == ["hookSpecificOutput"]) | .hookSpecificOutput |
          select(.hookEventName == "SessionStart") end |
        .additionalContext | strings |
        select(contains("boxlite-research") and contains("best practices") and
          contains("any question or decision, technical or not") and
          contains("simple or settled") and
          contains("uncertainty") and contains("offline") and
          (test("PRIVATE_INPUT|used-by:|placeholders:") | not))' <<<"$response")"; then
      bad "$manifest delivers only packaged research guidance on $source"
      continue
    fi
    [[ -n "$expected" ]] || expected="$reminder"
    check_eq "$manifest delivers the same reminder on $source" "$reminder" "$expected"
  done
  for source in resume compact fork invalid; do
    silent "$manifest skips $source" "{\"hook_event_name\":\"SessionStart\",\"source\":\"$source\"}"
  done
  silent "$manifest skips other events" '{"hook_event_name":"UserPromptSubmit","source":"startup"}'
  silent "$manifest skips invalid JSON" '{'
  silent "$manifest skips missing source" '{"hook_event_name":"SessionStart"}'
done

if [[ -n "$expected" ]]; then
  mkdir -p "$scratch/.agents/hooks"
  cp "$plugin/.agents/hooks/session-research.sh" "$scratch/.agents/hooks/"
  cp -R "$plugin/.agents/lib" "$scratch/.agents/"
  export PLUGIN_ROOT="$scratch" CLAUDE_PLUGIN_ROOT="$scratch"
  silent "missing prompt leaves startup usable" '{"hook_event_name":"SessionStart","source":"new"}'
fi
assert_result
