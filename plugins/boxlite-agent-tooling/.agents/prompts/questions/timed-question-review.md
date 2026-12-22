---
name: timed-question-review
used-by: .agents/lib/user-question.sh
placeholders: id, label_1, label_2
---
{
  "question": "Have you reviewed the diff and PR description? May I proceed? [{{id}}]",
  "header": "PR review",
  "multiSelect": false,
  "options": [
    {"label": {{label_1}}, "description": "Leave draft or uncreated."},
    {"label": {{label_2}}, "description": "Allow one retry."}
  ]
}
