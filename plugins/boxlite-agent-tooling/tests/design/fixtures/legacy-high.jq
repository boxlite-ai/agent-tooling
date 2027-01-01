# Seed a historical high-only failure from an owned failed review in the test repository.
include "audit-loop";
select(.verdict == "FAIL" and .progress.rounds[-1].kind == "FAIL")
| .findings |= map(sub("^critical:"; "high:"))
| .progress.rounds[-1].findings = (.findings | audit_loop_design_findings)
