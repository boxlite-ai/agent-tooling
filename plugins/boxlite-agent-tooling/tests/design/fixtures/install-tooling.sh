#!/usr/bin/env bash
# Seed the installer's shared record and a real cached Git checkout, without network access.
set -euo pipefail
plugin="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
# shellcheck source=../../../.agents/lib/git-environment.sh
source "$plugin/.agents/lib/git-environment.sh"
tooling_git_clear_repository_environment
cache="$(git -C "$1" rev-parse --path-format=absolute --git-common-dir)/agent-tooling"
checkout="$cache/fixture"
git init -q "$checkout"
mkdir -p "$checkout/plugins/boxlite-agent-tooling"
cp -R "$plugin/.githooks" "$checkout/plugins/boxlite-agent-tooling/"
git -C "$checkout" add plugins
git -C "$checkout" -c core.hooksPath=/dev/null -c commit.gpgsign=false \
  -c user.name=fixture -c user.email=test@example.invalid commit -qm tooling
revision="$(git -C "$checkout" rev-parse HEAD)"
mv "$checkout" "$cache/$revision"
printf '%s\n' "$revision" > "$cache/current"
