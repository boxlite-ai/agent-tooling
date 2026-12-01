#!/usr/bin/env bash
# Supply the preceding push receipt to suites focused on later PR gates.
fixture_push_target() { # base tip, base repo, base ref, head repo, head ref
  local head target
  head="$(git rev-parse HEAD)" || return 1
  target="$(jq -nc --arg head "$head" --arg base "${1:-$head}" --arg repo "${2:-example/repo}" \
    --arg ref "${3:-main}" --arg fork "${4:-example/repo}" --arg branch "${5:-feature}" \
    '{host:"github.com",candidate:$head,tip:$base,ancestor:$base,repo:$repo,ref:$ref,head_repo:$fork,head_ref:$branch}')" || return 1
  mkdir -p .agents/state
  jq -nc --argjson target "$target" '[$target]' > .agents/state/push-audit-targets.json
}
