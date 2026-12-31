---
name: pr-author-review-reply
used-by: .agents/lib/pr-author-review.sh
placeholders: review_question, sha
---
Review the diff and description. {{review_question}}

Post a new, unedited comment per commit.

```text
/reviewed {{sha}}
```

After the check passes, select **Ready for review**.
