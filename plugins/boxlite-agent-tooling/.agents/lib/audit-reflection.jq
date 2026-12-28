# Pure transition: [persisted cycle or null, request] -> validated next cycle.
include "audit-reconciliation";
include "audit-reflection-contract";
def keys_are($expected_keys): type == "object" and keys == ($expected_keys | sort);
def text: type == "string" and length > 0 and utf8bytelength <= 4096
  and (explode | all(. >= 32 and . != 127));
def identifier: text and test("^[A-Za-z0-9_-]{1,128}$");
# A verdict cycle belongs to one prompt; commit and push cycles to their Git subject (#756).
def context_ok:
  (if .gate == "verdict" then keys_are(["repo_root","session","epoch","branch","gate"]) and (.epoch | identifier)
   else keys_are(["repo_root","session","branch","gate"]) and (.gate | IN("commit","push")) end)
  and (.repo_root | text and startswith("/")) and (.session | identifier) and (.branch | text);
def input_ok:
  keys_are(["id","binding","snapshot","deadline"]) and (.id | identifier) and (.deadline | ar_timestamp)
  and (.binding | type == "object" and length > 0 and (tojson | utf8bytelength <= 4096))
  and (.snapshot | type == "object" and length > 0 and (tojson | utf8bytelength <= 327680));
# Advisories never decide a verdict, so a rewrite that changes only them is the same outcome.
def outcome_decision: if (.evidence | type) == "object" then del(.evidence.advisories) else . end;
# An incomplete review can still uncover a specific, proven defect.
def verdict_findings_supported:
  (.evidence.proof? // []) as $proof |
  if any(.history_review.coverage.unread[]?; . == "transcript") or any($proof[]; .status == "blocked")
  then all(.history_review.findings[]? | select(.id == "NEW");
    .evidence as $evidence |
    any($proof[]; .kind == "finding" and .status == "verified" and .evidence == $evidence))
  else true end;
def outcome_ok:
  (del(.history_review,.reflection_review,.deadline_review) | keys_are(["verdict","evidence"]))
  and (.verdict | IN("PASS","FAIL","ERROR","IN_PROGRESS","CANCELED","REFEREE"))
  and (.evidence | type == "string" or type == "object") and (tojson | utf8bytelength <= 65536);
def attempt_ok:
  keys_are(["id","input","outcome","reflection_hash","history_hash"]) and (.input | input_ok) and .id == .input.id
  and (.history_hash | type == "string" and test("^[0-9a-f]{64}$"))
  and (.reflection_hash | type == "string" and test("^([0-9a-f]{64})?$"))
  and (.outcome == null or (.outcome | outcome_ok))
  and (.outcome.deadline_review == null or audit_deadline_qualified(.outcome; .));
def state_ok:
  keys_are(["version","context","attempts","registry","history_hash","reflection","closed"])
  and .version == 1 and (.context | context_ok) and (.registry | ar_registry)
  and (.reflection | audit_reflection_stored)
  and (.closed | type == "array" and length <= 4 and all(.[]; type == "object"))
  and (.history_hash | type == "string" and test("^[0-9a-f]{64}$"))
  and (.attempts | type == "array" and length <= 16 and all(.[]; attempt_ok))
  and (([.attempts[].id] | unique | length) == (.attempts | length))
  and ([.attempts[] | select(.outcome == null)] | length <= 1)
  and all(.attempts[0:-1][]; .outcome != null and .outcome.verdict != "PASS");

if length != 2 then error("expected one request") else . end |
.[0] as $old | .[1] as $request |
if ($request.context | context_ok | not) then error("invalid cycle context")
elif $old != null and ($old | state_ok | not) then error("invalid history")
elif $old != null and $old.context != $request.context then error("wrong cycle context")
else $old // {version:1,context:$request.context,attempts:[],registry:[],history_hash:"",reflection:null,closed:[]} end |
if $operation == "prepare" then
  if ($request | keys_are(["context","attempt"]) | not) or ($request.attempt | input_ok | not)
  then error("invalid attempt input") else . end |
  [.attempts[] | select(.id == $request.attempt.id)] as $existing |
  if ($existing | length) > 0 then
    if $existing[0].input == $request.attempt then . else error("attempt input changed") end
  elif .attempts[-1].outcome.verdict == "PASS" then
    .closed = ((.closed + [del(.closed)]) | .[-4:]) |
    .attempts = [{id:$request.attempt.id,input:$request.attempt,outcome:null,reflection_hash:"",history_hash:""}] |
    .registry=[] | .reflection=null
  elif any(.attempts[]; .outcome == null) then error("another attempt is active")
  elif audit_history_exhausted($history_max_bytes)
  then error("audit history exhausted; report incomplete verification")
  elif (audit_reflection_ready | not) then error("reflection required before another audit; submit a current evidence-backed reflection")
  else .attempts += [{id:$request.attempt.id,input:$request.attempt,outcome:null,history_hash:"",
    reflection_hash:(if (audit_failure_ids | length) >= 2 then .reflection.hash else "" end)}] end
elif $operation == "record" then
  if ($request | keys_are(["context","id","outcome"]) | not) or ($request.outcome | outcome_ok | not)
  then error("invalid audit outcome") else . end |
  ([.attempts[].id] | index($request.id)) as $index |
  if $index == null then error("unknown attempt")
  elif .attempts[$index].outcome != null
    and (.attempts[$index].outcome | outcome_decision) != ($request.outcome | outcome_decision)
  then error("attempt outcome changed")
  # The same decision records again; the first outcome stays (#339).
  elif .attempts[$index].outcome != null then .
  elif .context.gate == "verdict" and ($request.outcome | verdict_findings_supported | not)
  then error("Each NEW finding in an incomplete review needs verified finding proof with identical evidence. Continue checking or apply the deadline policy.")
  else
    if $request.outcome.deadline_review != null
      and (audit_deadline_qualified($request.outcome; .attempts[$index]) | not)
    then error("invalid runtime deadline marker") else . end |
    audit_deadline_qualified($request.outcome; .attempts[$index]) as $deadline |
    if $request.outcome.verdict == "PASS" and $deadline
      and ((($request.outcome.history_review.coverage.unread // []) | length) > 0
        or $request.outcome.reflection_review.assessment == "unchecked")
      and (($request.outcome.evidence.advisories // []) | length) == 0
    then error("deadline-unchecked evidence requires advisories") else . end |
    audit_reflection_assess($request.outcome; .attempts[$index]) |
    if $request.outcome.verdict != "REFEREE" then .
    elif (audit_referee_due | not) then error("no referee is due for this history")
    elif ($request.outcome | audit_referee_outcome | not)
    then error("a referee upholds or retracts each open finding, and a retraction cites evidence")
    else . end |
    if $request.outcome.history_review != null then
      audit_reconcile($request.outcome.history_review; .attempts[$index]; $request.outcome.verdict; $deadline)
    elif (.registry | length) > 0 and ($request.outcome.verdict | IN("ERROR","CANCELED") | not)
    then error("history review is required for existing findings") else . end |
    .attempts[$index].outcome = $request.outcome
  end
elif $operation == "submit" and ($request | keys_are(["context","reflection"])) then
  audit_reflection_submit($request.reflection)
elif $operation == "status" and ($request | keys_are(["context"])) then .
else error("unknown audit operation") end
