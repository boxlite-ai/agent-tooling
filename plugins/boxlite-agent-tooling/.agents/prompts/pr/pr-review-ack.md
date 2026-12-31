---
name: pr-review-ack
used-by: .agents/hooks/preflight-pr-review.sh
placeholders: context, review_question
description: Human review acknowledgment and bounded recovery instructions.
---

Review required{{context}}. Apply boxlite-writing. {{review_question}}
Never infer, fabricate or pre-fill answers. Retry the same command only after the hook records approval.
