---
name: timed-question-disclosure
used-by: .agents/lib/user-question.sh
placeholders: prefix, id, label_1, label_2, host, role, snapshot, tree, head, profile
---
Private design disclosure requires approval before launch. Allow one {{host}} {{role}} run through its configured model service?

- Design, log, review history and checkout path. Snapshot `{{snapshot}}`.
- Tracked source `{{tree}}` and history at `{{head}}`.
- Destination profile `{{profile}}`.

Reply in this session with `{{prefix}} {{id}} {{label_1}}` or `{{prefix}} {{id}} {{label_2}}`.
