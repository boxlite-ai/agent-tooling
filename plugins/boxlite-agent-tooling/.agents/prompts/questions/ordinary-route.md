---
name: ordinary-route
used-by: .agents/hooks/question-research.sh
placeholders:
---
## Ask in plain text

This question tool can block past the 5-minute deadline, so ordinary questions cannot use it here.

- Claude: ask in plain text. Only the timed-prompt launcher allows cards, for questions researched with `--ordinary`.
- Codex: use `request_user_input_async` or plain text, never `request_user_input`.
