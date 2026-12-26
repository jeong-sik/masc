---
description: Generic tool-result guidance that is not tied to one domain — Tool_guidance.t closed variant picks the slot
category: tool
operator_surface: fragment
---
### broadcast_delivery_rejected (vars: request_id)
Broadcast persisted, but the explicit Keeper delivery was rejected; do not resend; request_id={{request_id}}

### broadcast_content_required
content is required. Good: content='Build complete, all tests pass.'.

### workspace_message_delivery_rejected
Workspace message persisted, but Keeper delivery was rejected; do not resend

### post_execution_hook_failed
Tool completed, but its post-execution hook failed; do not retry

### mcp_outcome_unknown
MCP tool outcome is unknown; do not retry this call id

### terminal_tool_completed
A terminal tool already completed. No further tools are admitted in this turn. Preserve its result and finish with your progress reply.

### withdrawn_before_start
This call did not run. It was withdrawn before it started. If the same call was not made since, it can be made again.

### turn_ended_before_start
This call did not run. The turn ended before it started.

### reject_verdict_requires_reason
REJECT verdict requires a non-empty reason

### reject_verdict_flaws_unusable (vars: detail)
REJECT verdict's flaws cannot be used: {{detail}}. Send the REJECT again with each flaw named once by a non-blank id with no whitespace at either end and a one-line description, or without flaws

### approve_verdict_takes_no_flaws
APPROVE verdict takes no flaws. Name a flaw that does not block in the reason and send APPROVE again without flaws, or send REJECT with the flaws that block

### no_metrics_found_for_agent (vars: agent)
no metrics found for agent: {{agent}}

### invalid_agent_card_action (vars: action_quoted, valid_actions)
invalid action {{action_quoted}}; expected one of: {{valid_actions}}
