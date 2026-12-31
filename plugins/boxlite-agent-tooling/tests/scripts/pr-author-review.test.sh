#!/usr/bin/env bash
# Exercise the public gate with a recording GitHub API double, without remote writes.
set -uo pipefail
unset PR_REVIEW_ALLOWED_ORG PR_REVIEW_MEMBERS_TOKEN

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
SCRIPT="$PLUGIN_ROOT/scripts/pr-author-review.sh"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TEST_DIR"' EXIT
HEAD_SHA=0123456789abcdef0123456789abcdef01234567
OLD_SHA=1111111111111111111111111111111111111111
BASE_REPO=boxlite-ai/agent-tooling
# shellcheck source=../lib/assert.sh
source "$PLUGIN_ROOT/tests/lib/assert.sh"
# shellcheck source=../../.agents/lib/reply-summary.sh
source "$PLUGIN_ROOT/.agents/lib/reply-summary.sh"
rc=0

cat > "$TEST_DIR/gh" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
method=GET
endpoint=""
filter="."
shift
while (( $# )); do
  case "$1" in
    -X|--method) method="$2"; shift 2 ;;
    --jq) filter="$2"; shift 2 ;;
    --input) shift 2 ;;
    *) endpoint="$1"; shift ;;
  esac
done
body=null
[[ "$method" == GET ]] || body="$(cat)"
jq -nc --arg method "$method" --arg endpoint "$endpoint" --argjson body "$body" \
  '{method:$method,endpoint:$endpoint,body:$body}' >> "$STUB_DIR/calls"
if [[ "$endpoint" == *"${STUB_ERROR_ENDPOINT:-__never__}"* && "$method" == "${STUB_ERROR_METHOD:-$method}" ]]; then
  printf 'gh: Server Error (HTTP 500)\n' >&2
  exit 1
fi
if [[ -n "${STUB_ERROR_STATUS:-}" && "$(jq -r '.state // ""' <<<"$body")" == "$STUB_ERROR_STATUS" ]]; then
  printf 'gh: Server Error (HTTP 500)\n' >&2
  exit 1
fi
case "$method $endpoint" in
  "GET orgs/boxlite-ai/members?"*)
    [[ "${GH_TOKEN:-}" == test-members ]] || exit 3
    if [[ -f "$STUB_DIR/members-next.json" ]] && [[ -f "$STUB_DIR/members-read" ]]; then
      cat "$STUB_DIR/members-next.json"
    else
      touch "$STUB_DIR/members-read"
      cat "$STUB_DIR/members.json"
    fi
    ;;
  "GET repos/boxlite-ai/agent-tooling/pulls/7")
    count=0
    [[ ! -f "$STUB_DIR/pr-reads" ]] || count="$(cat "$STUB_DIR/pr-reads")"
    count=$((count + 1)); printf '%s' "$count" > "$STUB_DIR/pr-reads"
    if [[ -f "$STUB_DIR/pr-$count.json" ]]; then
      jq -r "$filter" "$STUB_DIR/pr-$count.json"
    elif (( count > 1 )) && [[ -f "$STUB_DIR/pr-next.json" ]]; then
      jq -r "$filter" "$STUB_DIR/pr-next.json"
    else
      jq -r "$filter" "$STUB_DIR/pr.json"
    fi
    ;;
  "GET repos/boxlite-ai/agent-tooling/issues/7/comments?"*)
    page="${endpoint##*&page=}"
    if [[ -f "$STUB_DIR/comments-$page.json" ]]; then
      cat "$STUB_DIR/comments-$page.json"
    else
      printf '[]\n'
    fi
    ;;
  "GET repos/boxlite-ai/agent-tooling/issues/comments/"*)
    if [[ -f "$STUB_DIR/comment-live.json" ]]; then
      cat "$STUB_DIR/comment-live.json"
    else
      id="${endpoint##*/}"
      jq -s --argjson id "$id" 'add | .[] | select(.id == $id)' "$STUB_DIR"/comments-*.json
    fi
    ;;
  "GET repos/boxlite-ai/agent-tooling/commits/"*"/pulls?"*)
    cat "$STUB_DIR/associated.json"
    ;;
  "POST repos/boxlite-ai/agent-tooling/statuses/"*) printf '{}\n' ;;
  "POST repos/boxlite-ai/agent-tooling/issues/7/comments") printf '{"id":90}\n' ;;
  "PATCH repos/boxlite-ai/agent-tooling/issues/comments/"*) printf '{}\n' ;;
  "POST graphql")
    if [[ -f "$STUB_DIR/draft-response.json" ]]; then
      cat "$STUB_DIR/draft-response.json"
    else
      printf '{"data":{"convertPullRequestToDraft":{"pullRequest":{"id":"PR_test","isDraft":true}}}}\n'
    fi
    ;;
  *) printf 'unexpected API operation: %s %s\n' "$method" "$endpoint" >&2; exit 3 ;;
esac
STUB
chmod +x "$TEST_DIR/gh"

reset_case() {
  rm -f "$TEST_DIR/members-read"
  rm -f "$TEST_DIR"/*.json "$TEST_DIR/calls" "$TEST_DIR/pr-reads"
  jq -n --arg sha "$HEAD_SHA" --arg repo "$BASE_REPO" '
    {number:7,state:"open",node_id:"PR_test",draft:false,author_association:"CONTRIBUTOR",
     user:{id:42,login:"author",type:"User"},base:{repo:{full_name:$repo,fork:false,
       owner:{login:"boxlite-ai",type:"Organization"}}},
     head:{sha:$sha,ref:"feature",repo:{full_name:"contributor/agent-tooling"}}}' > "$TEST_DIR/pr.json"
  jq -n --arg sha "$OLD_SHA" --arg repo "$BASE_REPO" '
    {action:"opened",repository:{full_name:$repo},pull_request:{number:7,
     head:{sha:$sha,ref:"feature",repo:{full_name:"contributor/agent-tooling"}}}}' > "$TEST_DIR/event.json"
  printf '[]\n' > "$TEST_DIR/comments-1.json"
  printf '[]\n' > "$TEST_DIR/associated.json"
}

acknowledge() {
  jq -n --arg body "${1:-/reviewed $HEAD_SHA}" '
    [{id:80,user:{id:42,login:"author",type:"User"},body:$body,
      created_at:"2026-09-20T00:00:00Z",updated_at:"2026-09-20T00:00:00Z"}]' > "$TEST_DIR/comments-1.json"
}

run_gate() {
  env STUB_DIR="$TEST_DIR" GH_BIN="$TEST_DIR/gh" "$@" \
    bash "$SCRIPT" "$TEST_DIR/event.json" > "$TEST_DIR/stdout" 2> "$TEST_DIR/stderr"
  rc=$?
}

report() {
  if "$2"; then
    ok "$1"
  else
    bad "$1" "exit=$rc"
    cat "$TEST_DIR/stderr"
  fi
}

pending() {
  [[ "$rc" == 1 ]] && jq -se --arg sha "$HEAD_SHA" '
    [.[] | select(.endpoint == "repos/boxlite-ai/agent-tooling/statuses/" + $sha)] |
    length > 0 and .[-1].body.state == "pending" and
    .[-1].body.context == "Author reviewed the PR"' "$TEST_DIR/calls" >/dev/null
}

acknowledged() {
  [[ "$rc" == 0 ]] && jq -se --arg sha "$HEAD_SHA" '
    [.[] | select(.endpoint == "repos/boxlite-ai/agent-tooling/statuses/" + $sha)] |
    length == 2 and .[0].body.state == "pending" and .[1].body.state == "success" and
    .[1].body.context == "Author reviewed the PR"' "$TEST_DIR/calls" >/dev/null
}

no_success() {
  jq -se 'all(.[]; .body.state != "success")' "$TEST_DIR/calls" >/dev/null
}

failed_closed() { [[ "$rc" == 2 ]] && no_success; }
skipped() { [[ "$rc" == 0 && ! -e "$TEST_DIR/calls" ]]; }
invalid_event() { [[ "$rc" == 2 && ! -e "$TEST_DIR/calls" ]]; }

comment_event() {
  jq -n --arg repo "$BASE_REPO" --arg action "${1:-created}" --arg sha "$OLD_SHA" '
    {action:$action,repository:{full_name:$repo},issue:{number:7,pull_request:{}},
     comment:{id:80,user:{id:42,type:"User"},body:("/reviewed " + $sha)}}' > "$TEST_DIR/event.json"
}

edit_json() { # file, jq transformation
  jq "$2" "$1" > "$TEST_DIR/edited.json" && mv "$TEST_DIR/edited.json" "$1"
}

only_pr_metadata_writes() {
  jq -se 'all(.[]; .method == "GET" or
    (.endpoint | test("^repos/boxlite-ai/agent-tooling/(statuses/[0-9a-f]{40}|issues/7/comments|issues/comments/[0-9]+)$")) or
    (.method == "POST" and .endpoint == "graphql" and
      (.body.query | contains("convertPullRequestToDraft")) and
      (.body.query | contains("markPullRequestReadyForReview") | not)))' \
    "$TEST_DIR/calls" >/dev/null
}

draft_requested() {
  jq -se '[.[] | select(.method == "POST" and .endpoint == "graphql")] |
    length == 1 and (.[0].body.query | contains("convertPullRequestToDraft")) and
    .[0].body.variables.input.pullRequestId == "PR_test"' "$TEST_DIR/calls" >/dev/null
}

drafted() { pending && draft_requested; }
no_draft_write() { jq -se 'all(.[]; .endpoint != "graphql")' "$TEST_DIR/calls" >/dev/null; }
pending_without_draft_write() { pending && no_draft_write; }
acknowledged_without_draft_write() { acknowledged && no_draft_write; }

prompt_has_live_sha() {
  jq -se --arg sha "$HEAD_SHA" --arg old "$OLD_SHA" '
    [.[] | select(.method == "POST" and (.endpoint | endswith("/comments")))] |
    length == 1 and (.[0].body.body | contains("/reviewed " + $sha)) and
    (.[0].body.body | contains($old) | not)' "$TEST_DIR/calls" >/dev/null
}

published_prompt() {
  jq -ser '[.[] | select(.method == "POST" and (.endpoint | endswith("/comments"))) |
    .body.body] | select(length == 1) | first | select(length > 0)' "$TEST_DIR/calls"
}

short_review_prompt() {
  local body words
  body="$(published_prompt)" || return 1
  words="$(reply_summary_word_count "${body#*$'\n'}")" || return 1
  (( words <= 55 )) && [[ "$body" != *'## TL;DR'* && "$body" == *'@author'* &&
    "$body" == *'How it works'* && "$body" == *'required visuals'* &&
    "$body" == *$'```text\n/reviewed '"$HEAD_SHA"$'\n```'* ]]
}

no_reply_requested() {
  local body
  body="$(published_prompt)" || return 1
  [[ "$body" != *'/reviewed '* && "$body" != *'How it works'* ]]
}

reset_case
run_gate
report "an external fork without acknowledgment stays pending" pending
report "instructions name the live SHA instead of the event SHA" prompt_has_live_sha
report "pending comment fits 55 words and isolates the exact reply" short_review_prompt
report "an unacknowledged fork PR is converted to draft" drafted
report "the gate writes only PR comments, statuses, and draft state" only_pr_metadata_writes
pending_before_draft() {
  jq -se '.[1].body.state == "pending" and
    ([.[] | .endpoint] | index("graphql")) > 1' "$TEST_DIR/calls" >/dev/null
}
report "pending status is published before drafting" pending_before_draft
prompt_explains_ready() {
  jq -se 'any(.[]; .method == "POST" and (.endpoint | endswith("/comments")) and
    (.body.body | contains("Ready for review")))' "$TEST_DIR/calls" >/dev/null
}
report "instructions explain how to leave draft after acknowledging" prompt_explains_ready

reset_case
edit_json "$TEST_DIR/pr.json" '.draft = true'
run_gate
report "an existing draft stays pending without another draft mutation" pending_without_draft_write

reset_case
edit_json "$TEST_DIR/event.json" '.action = "ready_for_review"'
run_gate
report "marking ready without acknowledgment returns the PR to draft" drafted

reset_case
acknowledge
run_gate
report "a reviewed ready PR is not drafted" acknowledged_without_draft_write

reset_case
edit_json "$TEST_DIR/pr.json" '.draft = true'
acknowledge
run_gate
report "acknowledgment preserves a draft until its author marks ready" acknowledged_without_draft_write
report "acknowledgment ends the request for a reply" no_reply_requested

reset_case
run_gate STUB_ERROR_ENDPOINT=graphql
report "a failed draft mutation fails the handler and leaves pending status" failed_closed

for response in '{}' \
  '{"data":{"convertPullRequestToDraft":{"pullRequest":{"id":"PR_test","isDraft":false}}}}' \
  '{"data":{"convertPullRequestToDraft":{"pullRequest":{"id":"another_PR","isDraft":true}}}}' \
  '{"errors":[{"message":"denied"}],"data":{"convertPullRequestToDraft":{"pullRequest":{"id":"PR_test","isDraft":true}}}}'; do
  reset_case
  printf '%s\n' "$response" > "$TEST_DIR/draft-response.json"
  run_gate
  report "an unconfirmed draft conversion fails closed: $response" failed_closed
done

for invalid in '.node_id = ""' '.node_id = null' '.draft = "false"' 'del(.draft)'; do
  reset_case
  edit_json "$TEST_DIR/pr.json" "$invalid"
  run_gate
  report "invalid draft identity/state fails before mutation: $invalid" failed_closed
done

reset_case
jq -n --arg repo "$BASE_REPO" '{repository:{full_name:$repo},inputs:{pr_number:"7"}}' > "$TEST_DIR/event.json"
run_gate
report "manual dispatch payloads are no longer accepted" invalid_event

reset_case
comment_event created
edit_json "$TEST_DIR/event.json" '.comment.body = "/recheck-author-review"'
run_gate
report "a human recheck comment publishes instructions without acknowledging" pending

reset_case
comment_event created
edit_json "$TEST_DIR/event.json" '.comment.user.type = "Bot"'
run_gate
report "new bot comments are ignored before GitHub calls" skipped

reset_case
comment_event deleted
edit_json "$TEST_DIR/event.json" '.comment.user.type = "Bot"'
run_gate
report "deleting the bot instructions recreates the live-head prompt" prompt_has_live_sha

reset_case
jq -n --arg repo "$BASE_REPO" --arg sha "$HEAD_SHA" \
  '{action:"checks_requested",repository:{full_name:$repo},merge_group:{head_sha:$sha}}' > "$TEST_DIR/event.json"
run_gate
queue_acknowledged() {
  [[ "$rc" == 0 ]] && jq -se --arg sha "$HEAD_SHA" '
    length == 1 and .[0].method == "POST" and
    .[0].endpoint == "repos/boxlite-ai/agent-tooling/statuses/" + $sha and
    .[0].body.state == "success" and .[0].body.context == "Author reviewed the PR"' "$TEST_DIR/calls" >/dev/null
}
report "queue commits carry forward the required PR admission check" queue_acknowledged
run_gate STUB_ERROR_STATUS=success
queue_write_failed() { [[ "$rc" == 2 ]] && grep -q 'could not publish queue status' "$TEST_DIR/stderr"; }
report "queue status write errors fail the handler" queue_write_failed

for invalid in \
  '{"repository":{"full_name":"boxlite-ai/agent-tooling"},"inputs":{"pr_number":"7/../8"}}' \
  '{"repository":{"full_name":"boxlite-ai/agent-tooling"},"inputs":{"pr_number":"0"}}' \
  '{"repository":{"full_name":"boxlite-ai/agent-tooling"},"merge_group":{"head_sha":"bad"},"action":"checks_requested"}' \
  '{"repository":{"full_name":"boxlite-ai/agent-tooling"},"merge_group":{"head_sha":"0123456789abcdef0123456789abcdef01234567"},"action":"destroyed"}'; do
  reset_case
  printf '%s\n' "$invalid" > "$TEST_DIR/event.json"
  run_gate
  report "invalid dispatch or queue events fail before GitHub: $invalid" invalid_event
done

reset_case
edit_json "$TEST_DIR/pr.json" '.head.repo.full_name = "boxlite-ai/agent-tooling"'
run_gate
report "same-repository PRs require the same acknowledgment" pending
report "an unacknowledged same-repository PR is also drafted" drafted

for action in created edited deleted; do
  reset_case
  comment_event "$action"
  acknowledge
  run_gate
  report "$action events recompute from live comments, not the payload body" acknowledged
done

for body in "/reviewed $OLD_SHA" '/reviewed 0123456' "I say /reviewed $HEAD_SHA" \
  "/reviewed $HEAD_SHA extra" "/reviewed  $HEAD_SHA"; do
  reset_case
  acknowledge "$body"
  run_gate
  report "only the exact command for the current full SHA counts: $body" pending
done

reset_case
acknowledge $'  /reviewed '"$HEAD_SHA"$'\r\n'
run_gate
report "surrounding whitespace is harmless" acknowledged

for transformation in '.[0].user.id = 43' '.[0].user.type = "Bot"' \
  '.[0].updated_at = "2026-09-20T00:01:00Z"'; do
  reset_case
  acknowledge
  edit_json "$TEST_DIR/comments-1.json" "$transformation"
  run_gate
  report "another author, a bot, or an edited comment cannot acknowledge: $transformation" pending
done

reset_case
acknowledge
edit_json "$TEST_DIR/pr.json" '.user.type = "Bot"'
run_gate
report "a bot PR is not silently exempted" pending
bot_author_prompt() {
  pending && jq -se 'any(.[]; (.body.body // "") | contains("requires a human PR author"))' "$TEST_DIR/calls" >/dev/null
}
report "author-only instructions do not invite a bot to acknowledge" bot_author_prompt
report "a bot without delegation gets no reply command" no_reply_requested

member_comment() {
  reset_case
  acknowledge
  edit_json "$TEST_DIR/comments-1.json" '.[0] |= (.user = {id:43,type:"User",login:"member"} | .author_association = "MEMBER")'
}
with_org() { run_gate PR_REVIEW_ALLOWED_ORG=boxlite-ai "$@"; }
with_app() { with_org PR_REVIEW_MEMBERS_TOKEN=test-members "$@"; }

reset_case
edit_json "$TEST_DIR/pr.json" '.user = {id:49,type:"Bot",login:"dependabot[bot]"}'
with_org
report "eligible members get a live reply command on a bot PR" prompt_has_live_sha

member_comment
run_gate
report "membership alone cannot opt in a consumer" pending
member_comment
run_gate PR_REVIEW_ALLOWED_ORG=contributor
report "the fork owner cannot delegate on the base" pending
member_comment
with_org
report "a member can acknowledge an external fork" acknowledged_without_draft_write
member_prompt() {
  jq -se 'any(.[]; (.body.body // "") | contains("member of boxlite-ai")) and
    all(.[]; ((.body.description // "") | contains("PR author acknowledged")) | not)' "$TEST_DIR/calls" >/dev/null
}
report "the prompt names the organization and success does not claim an author action" member_prompt

member_comment
edit_json "$TEST_DIR/pr.json" '.user = {id:49,type:"Bot",login:"dependabot[bot]"} | .draft = true'
with_org
report "a human member can acknowledge a bot PR without marking ready" acknowledged_without_draft_write

for change in '.user.type="Bot"' '.user.id=null' '.user.id="43"' '.user.id=0' \
  '.updated_at="later"' '.body="/reviewed 0123456"' 'del(.author_association)' \
  '.author_association="OWNER"' '.author_association="COLLABORATOR"' \
  '.author_association="CONTRIBUTOR"' '.author_association="NONE"'; do
  member_comment
  edit_json "$TEST_DIR/comments-1.json" ".[0] |= ($change)"
  comment_event edited
  edit_json "$TEST_DIR/event.json" '.comment.author_association="MEMBER"'
  with_org
  report "event metadata cannot authorize a rejected comment: $change" drafted
done

for change in '.fork=true' 'del(.owner)' '.owner.type="User"' '.owner.login="elsewhere"'; do
  member_comment
  edit_json "$TEST_DIR/pr.json" ".base.repo |= ($change)"
  with_org
  report "delegation requires a verified base organization: $change" pending
done

for change in '.author_association="NONE"' '.user.id=44' '.id=81' '.user.type="Bot"'; do
  member_comment
  jq ".[0] | $change" "$TEST_DIR/comments-1.json" > "$TEST_DIR/comment-live.json"
  with_org
  report "the same member comment must still qualify on refetch: $change" pending
done

member_comment
edit_json "$TEST_DIR/comments-1.json" '.[0].author_association="CONTRIBUTOR"'
printf '[{"id":50,"type":"User"}]\n[{"id":43,"type":"User"}]\n' > "$TEST_DIR/members.json"
with_app
report "a private member is recognized by numeric ID on a later membership page" acknowledged

bot_member_case() {
  member_comment
  edit_json "$TEST_DIR/pr.json" '.user = {id:49,type:"Bot",login:"dependabot[bot]"}'
  printf '[{"id":43,"type":"User"}]\n' > "$TEST_DIR/members.json"
}

for response in '[]' '{}'; do
  for lookup in members members-next; do
    bot_member_case
    printf '%s\n' "$response" > "$TEST_DIR/$lookup.json"
    with_app
    report "no bot reply when $lookup returns $response" no_reply_requested
  done
done
bot_member_case
with_app STUB_ERROR_ENDPOINT=/members
report "no bot reply on membership API failure" no_reply_requested
bot_member_case
printf '[]\n' > "$TEST_DIR/comments-1.json"
with_app
report "a verified member list keeps the bot reply available" prompt_has_live_sha

for response in '[]' '[{"id":"43","type":"User"}]' '[{"id":43,"type":"User"}]\n{}'; do
  member_comment
  printf '[{"id":43,"type":"User"}]\n' > "$TEST_DIR/members.json"
  printf '%b\n' "$response" > "$TEST_DIR/members-next.json"
  with_app
  report "the fresh member list must confirm membership even with MEMBER: $response" pending
done

member_comment
with_app STUB_ERROR_ENDPOINT=/members
report "missing membership evidence cannot fall back to MEMBER in App mode" pending
author_fallback_prompt() {
  prompt_has_live_sha && [[ "$(published_prompt)" == *'@author only.'* ]]
}
report "only the human author gets the reply on membership failure" author_fallback_prompt
reset_case
acknowledge
with_app STUB_ERROR_ENDPOINT=/members
report "the author can acknowledge when membership lookup fails" acknowledged

member_comment
mv "$TEST_DIR/comments-1.json" "$TEST_DIR/delegate.json"
acknowledge
mv "$TEST_DIR/comments-1.json" "$TEST_DIR/comments-2.json"
jq '.[0].id=81 | . + [range(100;199) | {id:.,body:"unrelated"}]' "$TEST_DIR/delegate.json" > "$TEST_DIR/comments-1.json"
with_org
author_refetched() {
  acknowledged && jq -se 'any(.[]; .endpoint | endswith("/comments/80"))' "$TEST_DIR/calls" >/dev/null
}
report "a delegate on page one cannot hide the PR author on page two" author_refetched

reset_case
comment_event deleted
run_gate
report "deleting the only acknowledgment revokes success" pending
report "deleting the only acknowledgment drafts the PR" drafted

reset_case
acknowledge
jq '.[0] | .body = "withdrawn"' "$TEST_DIR/comments-1.json" > "$TEST_DIR/comment-live.json"
run_gate
report "an acknowledgment changed since pagination does not pass" pending
report "an edited acknowledgment drafts the PR" drafted

reset_case
acknowledge
mv "$TEST_DIR/comments-1.json" "$TEST_DIR/comments-2.json"
jq -n '[range(100;200) | {id:.,user:{id:43,type:"User"},body:"unrelated"}]' > "$TEST_DIR/comments-1.json"
run_gate
report "an acknowledgment on the second page is found" acknowledged

reset_case
for page in $(seq 1 10); do
  jq -n '[range(1;101) | {id:.,body:"unrelated"}]' > "$TEST_DIR/comments-$page.json"
done
run_gate
report "a full 1000-comment scan fails closed instead of silently truncating" failed_closed

reset_case
acknowledge
jq -n --arg sha "$HEAD_SHA" '[{number:8,state:"open",head:{sha:$sha}}]' > "$TEST_DIR/associated.json"
run_gate
report "another open PR sharing the head cannot inherit this acknowledgment" pending
report "an acknowledgment blocked by a shared head keeps the PR in draft" drafted
shared_head_prompt() {
  no_reply_requested && [[ "$(published_prompt)" == *'distinct commit'* ]]
}
report "a shared head requests a distinct commit instead of a reply" shared_head_prompt

reset_case
acknowledge
jq -n --arg sha "$HEAD_SHA" '[{number:8,state:"closed",head:{sha:$sha}}]' > "$TEST_DIR/associated.json"
run_gate
report "a closed PR sharing the head does not block acknowledgment" acknowledged

reset_case
acknowledge
jq --arg sha "$OLD_SHA" '.head.sha = $sha' "$TEST_DIR/pr.json" > "$TEST_DIR/pr-next.json"
run_gate
head_change_pending() {
  [[ "$rc" == 1 ]] && no_success && jq -se --arg sha "$OLD_SHA" '
    any(.[]; .endpoint == "repos/boxlite-ai/agent-tooling/statuses/" + $sha and .body.state == "pending")' \
    "$TEST_DIR/calls" >/dev/null
}
report "a head change during evaluation requires acknowledgment of the new head" head_change_pending
report "an unacknowledged replacement head drafts the PR" draft_requested

reset_case
for read_count in $(seq 1 6); do
  sha="$(printf '%040d' "$read_count")"
  jq --arg sha "$sha" '.head.sha = $sha' "$TEST_DIR/pr.json" > "$TEST_DIR/pr-$read_count.json"
done
run_gate
report "continuously changing heads stop after three attempts" failed_closed

# Capture a production-generated prompt, then feed it back as an existing bot comment.
reset_case
run_gate
jq -s '[.[] | select(.method == "POST" and (.endpoint | endswith("/comments"))) |
  {id:90,user:{id:41898282,login:"github-actions[bot]",type:"Bot"},body:.body.body}]' \
  "$TEST_DIR/calls" > "$TEST_DIR/comments-1.json"
edit_json "$TEST_DIR/pr.json" '.draft = true'
rm "$TEST_DIR/calls" "$TEST_DIR/pr-reads"
run_gate
no_prompt_write() {
  pending && jq -se 'all(.[]; .method == "GET" or (.endpoint | contains("/statuses/")))' "$TEST_DIR/calls" >/dev/null
}
report "an unchanged bot prompt is neither duplicated nor edited" no_prompt_write

comment_event edited
edit_json "$TEST_DIR/event.json" '.comment.user.type = "Bot"'
edit_json "$TEST_DIR/comments-1.json" '.[0].body += " outdated"'
rm "$TEST_DIR/calls" "$TEST_DIR/pr-reads"
run_gate
patched_prompt() {
  pending && jq -se 'any(.[]; .method == "PATCH" and .endpoint == "repos/boxlite-ai/agent-tooling/issues/comments/90")' \
    "$TEST_DIR/calls" >/dev/null
}
report "editing the bot instructions repairs the prompt in place" patched_prompt

edit_json "$TEST_DIR/comments-1.json" '.[0].user = {id:43,login:"github-actions[bot]",type:"User"}'
rm "$TEST_DIR/calls" "$TEST_DIR/pr-reads"
run_gate
no_forged_prompt_edit() {
  pending && jq -se 'all(.[]; .method != "PATCH")' "$TEST_DIR/calls" >/dev/null
}
report "a human cannot impersonate the bot prompt" no_forged_prompt_edit

for endpoint in '/pulls/7' '/statuses/' '/issues/7/comments?' '/issues/comments/80' '/pulls?'; do
  reset_case
  acknowledge
  run_gate "STUB_ERROR_ENDPOINT=$endpoint"
  report "API errors fail closed: $endpoint" failed_closed
done

reset_case
run_gate STUB_ERROR_ENDPOINT='/issues/7/comments' STUB_ERROR_METHOD=POST
report "a failed instruction comment leaves the status pending" failed_closed
report "a failed instruction comment does not prevent drafting" draft_requested

reset_case
acknowledge
run_gate STUB_ERROR_STATUS=success
success_write_failed() { [[ "$rc" == 2 ]] && grep -q 'could not publish success' "$TEST_DIR/stderr"; }
report "a failed success-status write is reported as an API error" success_write_failed

reset_case
acknowledge
printf '{}\n' > "$TEST_DIR/associated.json"
run_gate
report "a malformed associated-PR response cannot grant success" failed_closed

for invalid in '{}' '{"number":7,"head":{"sha":"bad"}}'; do
  reset_case
  printf '%s\n' "$invalid" > "$TEST_DIR/pr.json"
  run_gate
  report "invalid live PR state fails closed: $invalid" failed_closed
done

reset_case
printf '{"message":"not a comment list"}\n' > "$TEST_DIR/comments-1.json"
run_gate
report "a malformed comment response cannot pass" failed_closed

reset_case
edit_json "$TEST_DIR/pr.json" '.state = "closed"'
run_gate
closed_skipped() { [[ "$rc" == 0 ]] && jq -se 'all(.[]; .method == "GET")' "$TEST_DIR/calls" >/dev/null; }
report "closed PRs receive no writes" closed_skipped

reset_case
printf '{"action":"created","issue":{"number":7}}\n' > "$TEST_DIR/event.json"
run_gate
report "ordinary issue comments are ignored" skipped

for invalid in '{bad' '{}' '{"repository":{"full_name":"../repo"},"pull_request":{"number":7},"action":"opened"}' \
  '{"repository":{"full_name":"owner/repo"},"pull_request":{"number":0},"action":"opened"}' \
  '{"repository":{"full_name":"owner/repo"},"pull_request":{"number":7},"action":"unknown"}'; do
  reset_case
  printf '%s\n' "$invalid" > "$TEST_DIR/event.json"
  run_gate
  report "invalid events fail before GitHub: $invalid" invalid_event
done

fixture_plugin="$TEST_DIR/prompt-plugin"
mkdir -p "$fixture_plugin/scripts" "$fixture_plugin/.agents/lib" "$fixture_plugin/.agents/prompts/pr"
cp "$SCRIPT" "$fixture_plugin/scripts/"
cp "$PLUGIN_ROOT/.agents/lib/"{pr-author-review,subagent,user-question,hook-host,reply-summary,concise-writing,github-writing}.sh \
  "$PLUGIN_ROOT/.agents/lib/reply-summary.pl" "$fixture_plugin/.agents/lib/"
SCRIPT="$fixture_plugin/scripts/pr-author-review.sh"
cp "$PLUGIN_ROOT/.agents/prompts/pr/"*.md "$fixture_plugin/.agents/prompts/pr/"
cat > "$fixture_plugin/.agents/prompts/pr/pr-author-review.md" <<'PROMPT'
---
name: fixture
---
## TL;DR

Review the current diff.

Fixture. {{result}} {{eligibility}}

{{reply}}
PROMPT
printf 'First review question\n' > "$fixture_plugin/.agents/prompts/pr/pr-review-question.md"
prompt_contains_fixture() {
  pending && jq -se --arg sha "$HEAD_SHA" --arg question "$expected_question" '
    any(.[]; .method == "POST" and (.endpoint | endswith("/comments")) and
      (.body.body | contains("Fixture.")) and
      (.body.body | contains("/reviewed " + $sha)) and
      (.body.body | contains("@author only.")) and
      (.body.body | contains($question)) and
      (.body.body | contains("name: fixture") | not))' "$TEST_DIR/calls" >/dev/null
}
reset_case
expected_question='First review question'
run_gate
report "author review renders the prompt document and shared question" prompt_contains_fixture
# shellcheck disable=SC2016 # Prompt text must remain literal when loaded.
expected_question='Reloaded question: $(printf injected) `printf injected`'
printf '%s\n' "$expected_question" > "$fixture_plugin/.agents/prompts/pr/pr-review-question.md"
reset_case
run_gate
report "next author review reloads the shared question as literal text" prompt_contains_fixture

for prompt_name in pr/pr-author-review pr/pr-review-question pr/pr-author-review-reply; do
  prompt_file="$fixture_plugin/.agents/prompts/$prompt_name.md"
  cp "$prompt_file" "$TEST_DIR/prompt-backup"
  for invalid in missing empty unresolved; do
    case "$invalid" in
      missing) rm -f "$prompt_file" ;;
      empty) printf ' \n' > "$prompt_file" ;;
      unresolved) printf '{{missing_value}}\n' > "$prompt_file" ;;
    esac
    reset_case
    [[ "$prompt_name" == pr/pr-author-review-reply ]] || acknowledge
    run_gate
    report "$invalid $prompt_name blocks publication" failed_closed
  done
  cp "$TEST_DIR/prompt-backup" "$prompt_file"
done

printf 'Review the current diff.\n' > "$fixture_plugin/.agents/prompts/pr/pr-author-review.md"
reset_case
acknowledge
run_gate
report "short bot comments can omit summary headings" acknowledged

printf 'Review this commit.\n\n%.0s' {1..27} > "$fixture_plugin/.agents/prompts/pr/pr-author-review.md"
reset_case
acknowledge
run_gate
no_invalid_prompt() {
  failed_closed && jq -se 'all(.[]; .method == "GET" or
    (.endpoint | contains("/comments") | not))' "$TEST_DIR/calls" >/dev/null
}
report "81 words without a summary cannot be published" no_invalid_prompt

printf 'One. Two. Three. Four.\n' > "$fixture_plugin/.agents/prompts/pr/pr-author-review.md"
reset_case
acknowledge
run_gate
report "short bot comments still enforce paragraph limits" no_invalid_prompt

printf '## TL;DR\n\nPer our private conversation, PRIVATE_CANARY.\n' > "$fixture_plugin/.agents/prompts/pr/pr-author-review.md"
reset_case
acknowledge
run_gate
private_prompt_rejected() {
  no_invalid_prompt && grep -q 'private context' "$TEST_DIR/stderr" &&
    ! grep -q PRIVATE_CANARY "$TEST_DIR/stderr"
}
report "generated private context is rejected without echoing it" private_prompt_rejected
reset_case
acknowledge
edit_json "$TEST_DIR/comments-1.json" '. += [{id:90,
  user:{id:41898282,login:"github-actions[bot]",type:"Bot"},
  body:"<!-- boxlite-agent-tooling:author-review -->\nPrevious prompt"}]'
run_gate
report "private context cannot replace an existing bot comment" private_prompt_rejected

assert_result
