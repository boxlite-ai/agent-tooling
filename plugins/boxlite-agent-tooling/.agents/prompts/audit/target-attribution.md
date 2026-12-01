---
name: target-attribution
used-by: .agents/hooks/preflight-commit-push.sh, .agents/hooks/audit/run-commit-push-audit.sh
placeholders:
---

- For each verified target, compare the triggering path before and after integration. Include staged changes for a commit.
- Record unchanged out-of-scope defects in target_defects with stable ID, severity, target index and tip, both observations and acceptance rationale.
- Link retracted blockers to those IDs. Reassess exclusions after retargeting. Reopen for new callers, greater impact or broken promises.
- Missing evidence grants no exemption. Each push update owns its comparison.
- For a previously retained ID, keep its ID and severity or cite `[ID]` and `Evidence:` in the new blocker or verified closure.
