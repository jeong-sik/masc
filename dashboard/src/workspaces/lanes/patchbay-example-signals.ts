/** Events supplied by the offline lessons, just like their fictional people
 * and groups. Never fill in a missing workspace signal with these examples. */
import type { SignalFields } from '../../patchbay/patchbay-model'

const linked = ['goal', 'has_ref_task', 'has_ref_goal'] as const
const receipt = [...linked, 'has_ref_verification'] as const
export const exampleSignals = {
  task: { canNameActor: true, filters: linked },
  submission: { canNameActor: true, filters: receipt },
  accepted: { canNameActor: false, filters: [...receipt, 'verdict_approved'] },
  rejected: { canNameActor: false, filters: [...receipt, 'verdict_rejected'] },
  board: { canNameActor: true, filters: ['has_ref_board_post'] },
  goal: { canNameActor: true, filters: ['goal', 'has_ref_goal'] },
  criterion: { canNameActor: false, filters: ['goal', 'has_ref_goal'] },
  turn: { canNameActor: true, filters: [] },
  check: { canNameActor: true, filters: [...linked, 'has_ref_check'] },
  approval: { canNameActor: true, filters: [...linked, 'tool'] },
  idle: { canNameActor: false, filters: [] },
  tool: { canNameActor: true, filters: ['tool'] },
  publication: { canNameActor: false, filters: ['has_ref_addon_output'] },
} as const satisfies Record<string, SignalFields>
