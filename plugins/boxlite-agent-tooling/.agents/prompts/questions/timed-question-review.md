---
name: timed-question-review
used-by: .agents/lib/user-question.sh
placeholders: id, label_1, label_2
---
{
  "question": "Recommendation — Review first | Why — The diff should match the description. | Trade-off — Delay | Source — [Google](https://google.github.io/eng-practices/review/reviewer/navigate.html) | Question — Have you reviewed both, and may I proceed [{{id}}]?",
  "header": "PR review",
  "multiSelect": false,
  "options": [
    {"label": {{label_1}}, "description": "Leave draft or uncreated."},
    {"label": {{label_2}}, "description": "Allow one retry."}
  ]
}
