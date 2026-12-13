---
name: worker-required
used-by: .agents/hooks/preflight-design-doc.sh
placeholders: plugin_root
---
The hook can launch before shell approval. Check disclosure for all inputs first.
If public design proof is missing, the hook requires a separate typed approval before launch.

Use this exact Bash action, then retry the edit:
bash "{{plugin_root}}/scripts/design-doc.sh" run
