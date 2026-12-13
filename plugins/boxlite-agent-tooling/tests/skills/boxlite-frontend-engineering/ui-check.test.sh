#!/usr/bin/env bash
# boxlite-frontend-engineering: SKILL.md budget, copied-reference hashes, and ui-check.mjs behavior.
# Browser cases need npm registry access and Chrome, Edge or Playwright Chromium; without them they
# print SKIP, or fail when UI_CHECK_REQUIRE_BROWSER=1.
set -euo pipefail
test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
skill="$test_dir/../../../.agents/skills/boxlite-frontend-engineering"
check="$skill/scripts/ui-check.mjs"
for dependency in node npm python3 jq shasum; do
  command -v "$dependency" >/dev/null || { printf 'Missing dependency: %s\n' "$dependency" >&2; exit 2; }
done
scratch="$(mktemp -d "${TMPDIR:-/tmp}/ui-check-test.XXXXXX")"
server_pid=''
cleanup() {
  if [[ -n "$server_pid" ]]; then { kill "$server_pid" && wait "$server_pid"; } 2>/dev/null || true; fi
  rm -rf "$scratch"
}
trap cleanup EXIT
export BOXLITE_UI_CHECK_CACHE="$scratch/cache"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
ok() { printf 'ok: %s\n' "$*"; }

# run_check NAME ARGS...: sets status, out, err.
run_check() {
  local name="$1"; shift
  status=0
  node "$check" --out "$scratch/out-$name" "$@" >"$scratch/$name.out" 2>"$scratch/$name.err" || status=$?
  out="$(cat "$scratch/$name.out")"; err="$(cat "$scratch/$name.err")"
}

lines="$(wc -l < "$skill/SKILL.md")"
(( lines < 150 )) || fail "SKILL.md has $lines lines; budget is under 150"
ok "SKILL.md has $lines lines"

while IFS=$'\t' read -r file bytes sha; do
  [[ -f "$skill/references/$file" ]] || fail "copied reference missing: $file"
  actual_bytes="$(wc -c < "$skill/references/$file" | tr -d ' ')"
  actual_sha="$(shasum -a 256 "$skill/references/$file" | cut -d ' ' -f 1)"
  [[ "$actual_bytes" == "$bytes" && "$actual_sha" == "$sha" ]] || fail "copied reference changed: $file"
done < <(jq -r '.files[] | [.path, .bytes, .sha256] | @tsv' "$skill/references/sources.json")
ok "copied references match sources.json"

run_check no-url
[[ $status == 2 && "$err" == *usage:* ]] || fail "no URL: status $status, stderr: $err"
run_check file-url file:///etc/hosts
[[ $status == 2 && "$err" == *"only http: and https:"* ]] || fail "file URL: status $status, stderr: $err"
run_check bad-option --bogus http://127.0.0.1/
[[ $status == 2 && "$err" == *"unknown option --bogus"* ]] || fail "bad option: status $status, stderr: $err"
ok "argument errors exit 2 before any install"

python3 -I -c '
import functools, http.server, sys
class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args): pass
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Quiet, directory=sys.argv[1]))
print(server.server_address[1], flush=True)
server.serve_forever()
' "$test_dir/fixtures" > "$scratch/port" 2>/dev/null &
server_pid=$!
for _ in $(seq 50); do [[ -s "$scratch/port" ]] && break; sleep 0.1; done
base="http://127.0.0.1:$(cat "$scratch/port")"

run_check clean "$base/clean.html"
if [[ $status == 2 && ( "$err" == *"npm ci failed"* || "$err" == *"no browser could start"* ) ]]; then
  [[ "${UI_CHECK_REQUIRE_BROWSER:-0}" != 1 ]] || fail "browser cases unavailable: $err"
  printf 'SKIP: browser cases (%s)\n' "$err"
  exit 0
fi
[[ $status == 0 ]] || fail "clean page: status $status, stdout: $out, stderr: $err"
[[ "$out" == *"0 violations"* && "$out" == *"focus order: Save → Delete"* ]] || fail "clean page report: $out"
for width in 375 768 1280; do
  [[ -s "$scratch/out-clean/127-0-0-1-$(cat "$scratch/port")-clean-html-$width.png" ]] || fail "missing $width px screenshot"
done
ok "clean page passes with three screenshots and its focus order"

run_check defects "$base/defects.html"
[[ $status == 1 ]] || fail "defect page: status $status, stdout: $out, stderr: $err"
for rule in button-name color-contrast document-title; do
  [[ "$out" == *" $rule "* ]] || fail "defect page misses $rule: $out"
done
grep -Eq 'focus-visible +button\.no-focus +widths: all' <<<"$out" || fail "defect page misses focus on .no-focus: $out"
! grep -Eq 'focus-visible +button\.(save|icon-delete)' <<<"$out" || fail "focus false positive: $out"
jq -e 'length == 1 and (.[0].violations | length) == 4' "$scratch/out-defects/report.json" >/dev/null \
  || fail "report.json does not hold exactly four violations"
ok "defect page reports axe rules and the missing focus indicator, exit 1"

run_check no-browser --browser "$scratch/no-such-browser" "$base/clean.html"
[[ $status == 2 && "$err" == *"npx playwright@1.66.0 install chromium"* ]] || fail "missing browser: status $status, stderr: $err"
ok "missing browser exits 2 and names the install command"

printf '#!/bin/sh\nexit 1\n' > "$scratch/broken-browser"
chmod +x "$scratch/broken-browser"
run_check broken-browser --browser "$scratch/broken-browser" "$base/clean.html"
[[ $status == 2 && "$err" == *"an agent sandbox may block it"* ]] || fail "browser that fails to start: status $status, stderr: $err"
ok "an installed browser that fails to start exits 2 with the sandbox hint"

run_check many "$base/many.html"
[[ $status == 0 && "$out" == *"focus check stopped at its 50-stop limit"* ]] || fail "many controls: status $status, stdout: $out"
jq -e '.[0].focusCapped == true' "$scratch/out-many/report.json" >/dev/null || fail "report.json lacks focusCapped"
ok "a page past 50 tab stops reports the limit and exits 0"

run_check offset "$base/offset.html"
[[ $status == 0 && "$out" != *focus-visible* ]] || fail "offset ring reported missing: status $status, stdout: $out"
ok "a focus ring drawn 10 px outside its control passes"

run_check query "$base/clean.html?tab=a" "$base/clean.html?tab=b"
shots="$(find "$scratch/out-query" -name '*.png' | wc -l | tr -d ' ')"
[[ $status == 0 && $shots == 6 ]] || fail "query URLs: status $status, $shots screenshots"
ok "URLs that differ only by query keep separate screenshots"

run_check down "http://127.0.0.1:9/"
[[ $status == 2 && "$err" == *"start the app or fix the URL"* ]] || fail "unreachable app: status $status, stderr: $err"
ok "unreachable app exits 2"
