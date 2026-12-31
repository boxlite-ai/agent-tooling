---
name: pr-author-review-reply
used-by: .agents/lib/pr-author-review.sh
placeholders: reviewer, sha
---
{{reviewer}}, review the diff and description, then post this command.

```text
/reviewed {{sha}}
```
