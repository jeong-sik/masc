// Patchbay_passage.not_delivered_to_string. A receiver refusal has its own
// outcome in a passage. Only the dashboard presentation groups it with these.
export const notDeliveredReasons = [
  'keeper_absent',
  'operator_patch_required',
  'owner_mismatch',
  'patch_owner_inactive',
  'addon_not_live',
  'addon_ambiguous',
  'goal_links_unread',
  'no_group_member',
  'self_running_loop',
  'no_pointer',
  'group_members_unread',
  'keeper_owner_unread',
  'quorum_short',
  'gate_unread',
  'gate_shut',
  'writer_filtered',
] as const

export type NotDeliveredReason = (typeof notDeliveredReasons)[number]
