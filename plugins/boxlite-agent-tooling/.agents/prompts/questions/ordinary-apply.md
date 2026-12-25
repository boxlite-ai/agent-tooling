---
name: ordinary-apply
used-by: scripts/continue-timed-prompts.sh, .agents/hooks/ordinary-question.sh
placeholders: items
---
No reply in 5 minutes. Unless the human replied after the question, apply each recommendation now and say you took it. A later reply can still change it.

{{items}}
