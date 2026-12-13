# Closed outbound messages. Role selection belongs to the caller, never the record.
include "audit-recovery";

def task_contract($role):
  {repo_root:"absolute path",design_url:"string",content_sha256:"sha256"} as $design
  | {parent_session_id:"string",parent_host:"string",audit_started_at:"timestamp"} as $parent
  | {repo_root:"absolute path",expected_branch:"string"} as $repo
  | {operation_kind:"operation",target_command:"string"} as $git
  | {history_context:"context",history_cli:"absolute path",attempt_id:"string",history_path:"absolute path"} as $history
  | if $role == "auditor" then
      {required:$design,optional:{prior_findings:"lines",referee_review:"decisions",shrink_review:"completed shrink"}}
    elif $role == "advisor" then
      {required:($design + {verdict:"verdict",findings:"lines",advisories:"lines"})}
    elif $role == "referee" then {required:{content_sha256:"sha256",findings:"lines"}}
    elif $role == "commit-push-task" or $role == "commit-push-referee" then
      {required:($repo + $git + {expected_head:"string",dossier_path:"absolute path"}),
       optional:($parent + $history + {api_source_json:"serialized API source"}),group:($history|keys),
       require_group:($role=="commit-push-referee")}
    elif $role == "commit-push-runner" then
      {required:($repo + $git + $parent + {target_command_truncated:"boolean",target_command_bytes:"bytes",
        index_tree:"string",api_source:"API source or null",api_report:"string",api_report_sha256:"string"})}
    elif $role == "verdict-runner" then
      {required:($repo + $parent + {dossier_path:"absolute path",previous_dossier_path:"string",
        audit_generation:"string",expected_head:"string",history_path:"absolute path"})}
    else error("audit-task: unknown role") end;

def task_api_source:
  recovery_keys(["kind","base","head","candidate"]) and (.kind | IN("commit","push"))
  and all(.base,.head,.candidate; type=="string" and test("^[0-9a-f]{40}([0-9a-f]{24})?$"))
  and (.kind != "push" or .candidate == .head);

def task_accepts($kind):
  if $kind == "string" or $kind == "boolean" then type == $kind
  elif $kind == "absolute path" then type == "string" and test("^(/|[A-Za-z]:[/\\\\]|\\\\\\\\)")
  elif $kind == "sha256" then recovery_hash
  elif $kind == "lines" then type == "array" and all(.[]; type == "string" and length > 0 and (test("[[:cntrl:]]")|not))
  elif $kind == "decisions" then recovery_decisions and length > 0
  elif $kind == "completed shrink" then
    recovery_reservation("shrink") and (has("worker_provenance")|not)
    and (.original_design | type == "string" and length > 0) and (.result.removed_scope | length > 0)
  elif $kind == "verdict" then IN("PASS","FAIL")
  elif $kind == "operation" then IN("commit","push")
  elif $kind == "timestamp" then type == "string" and test("^[0-9]+$")
  elif $kind == "context" then type == "string" and (fromjson|type == "object")
  elif $kind == "bytes" then type == "number" and . >= 0 and . == floor
  elif $kind == "serialized API source" then type == "string" and (fromjson|task_api_source)
  elif $kind == "API source or null" then . == null or task_api_source
  else error("unknown field type") end;

def task_type_description:
  if . == "decisions" then [recovery_decision_fields] | tojson
  elif . == "completed shrink" then recovery_shrink_fields | tojson
  elif . == "lines" then "array of one-line strings"
  elif . == "verdict" then "PASS or FAIL"
  elif . == "operation" then "commit or push"
  elif . == "timestamp" then "Unix seconds string"
  elif . == "context" then "serialized JSON object"
  else . end;

def checked_task($role):
  task_contract($role) as $spec | . as $record
  | ($spec.required + $spec.optional) as $fields
  | def reject($why): error("audit-task \($role) pre-dispatch: \($why)");
    if type != "object" then reject("expected one object")
    elif (keys - ($fields|keys)) != [] then reject("unexpected fields")
    elif (($spec.required|keys) - keys) != [] then reject("missing " + ((($spec.required|keys) - keys)|first))
    elif $spec.group and ($spec.require_group or any($spec.group[]; . as $k | $record | has($k)))
      and ($spec.group - keys) != [] then reject("incomplete history")
    else . end
  | reduce keys[] as $key (.;
      if (.[$key] | try task_accepts($fields[$key]) catch false) then .
      else reject("invalid " + $key) end)
  | if $role == "advisor" and ((.verdict=="PASS") != (.findings==[])) then reject("verdict/findings mismatch")
    elif $role == "referee" and .findings==[] then reject("empty findings")
    elif .api_source_json and ((.api_source_json | fromjson) | .kind!=$record.operation_kind or .head!=$record.expected_head)
      then reject("inconsistent api_source_json")
    elif $role == "commit-push-runner" and
      (.target_command_truncated != (.target_command_bytes > 2048) or
       (if .api_source == null then .api_report!="" or .api_report_sha256!=""
        else .api_source.kind!=.operation_kind or .api_report=="" or (.api_report_sha256|recovery_hash|not) end))
      then reject("inconsistent command or API evidence")
    else . end
  | "Audit input v1 (\($role))" as $header
  | {record:.,description:(
      if $role == "commit-push-runner" then
        $header + "\nRequired: " + ($fields | keys | join(","))
      else [$header,"", "| Field | Requirement |","| --- | --- |",
       ($fields|to_entries[]| .key as $key
        | (if ($spec.required|has($key)) or ($spec.require_group and ($spec.group|index($key)))
           then "Required" else "Optional" end) as $label
        | "| `\($key)` | \($label) \(.value | task_type_description) |")] | join("\n") end)};

# Internal history includes ownership metadata and consumed actions. Only project
# a completed comparison for its exact candidate, retaining the original budget.
def design_review_evidence:
  .state as $state | $state.recovery_state as $recovery
  | if $recovery == null then {}
    elif $state.url != .url then error("audit-task: recovery design mismatch")
    else
      ({view:$state.progress,recovery:$recovery,exhausted:false}|recovery_checked) as $checked
      | $checked.recovery.shrink as $s
      | (if ($recovery.referee.result|length)>0 then {referee_review:$recovery.referee.result} else {} end) as $ref
      | if $s == null then $ref
        elif $s.result == null then error("audit-task: missing shrink_review.result")
        elif $s.result.removed_scope == [] then $ref
        elif $s.result.candidate_sha256 == .snapshot.snapshot_sha256 then
          $ref + {shrink_review:($s|del(.worker_provenance))}
        elif $state.progress.history_complete and ($state.progress.rounds|length) > $s.round + 1 then $ref
        else error("audit-task: restore the unreviewed Shrink candidate snapshot") end
    end;
