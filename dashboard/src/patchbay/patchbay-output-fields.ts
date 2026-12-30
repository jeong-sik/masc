/** The event on the selected output determines what a filter can inspect.
 * Patchbay_producer.envelope supplies the references. Patchbay_signal.filter_matches_envelope
 * reads verdicts and tool names from the fact itself, not from the references. */
import type { ParsedFilterKind, ParsedOutJack } from './patchbay-model'

type Kind = Exclude<ParsedFilterKind, 'custom'>
const goals = ['has_ref_goal', 'goal'] as const
const tasks = ['has_ref_task', ...goals] as const
const submissions = ['has_ref_verification', ...tasks] as const
const verdicts = ['verdict_approved', 'verdict_rejected', ...submissions] as const
const addon = ['has_ref_addon_output'] as const

/** A switch or gate passes its input on. A module's "all" output takes the
 * union of its events. Never infer an event from the spelling of a jack ID. */
export function outputFields(source: ParsedOutJack | null): {
  readonly filters: readonly Kind[]
  /** An envelope for this output may name a Keeper as its actor. */
  readonly canNameActor: boolean
} {
  if (!source) return { filters: [], canNameActor: false }
  const { port, owner } = source
  switch (port.kind) {
    case 'addon_output':
    case 'addon_action_completed': return { filters: addon, canNameActor: false }
    case 'goal_event': return { filters: goals, canNameActor: true }
    case 'task_created':
    case 'task_claimed':
    case 'task_started':
    case 'task_done':
    case 'task_cancelled':
    case 'check_passed':
    case 'check_failed':
    case 'check_stopped':
    case 'check_invalid': return { filters: tasks, canNameActor: true }
    case 'task_submitted': return { filters: submissions, canNameActor: true }
    case 'verdict_approved': return { filters: ['verdict_approved', ...submissions], canNameActor: true }
    case 'verdict_rejected':
    case 'verdict_stopped': return { filters: ['verdict_rejected', ...submissions], canNameActor: true }
    case 'approval_requested':
    case 'approval_approved':
    case 'approval_rejected': return { filters: ['tool', ...tasks], canNameActor: true }
    case 'tool_called':
    case 'tool_succeeded':
    case 'tool_failed': return { filters: ['tool'], canNameActor: true }
    case 'utility_fire':
    case 'switch_branch': return { filters: ['tool', ...verdicts, ...addon], canNameActor: true }
    case 'all':
      switch (owner.kind) {
        case 'domain':
          switch (owner.source) {
            case 'tasks': return { filters: submissions, canNameActor: true }
            case 'verifier': return { filters: verdicts, canNameActor: true }
            case 'goals': return { filters: goals, canNameActor: true }
            case 'board': return { filters: [], canNameActor: true }
          }
        case 'addon': return { filters: addon, canNameActor: false }
        case 'goal': return { filters: goals, canNameActor: true }
        case 'tool': return { filters: ['tool'], canNameActor: true }
        case 'group':
        case 'keeper': return { filters: ['tool', ...verdicts], canNameActor: true }
        case 'utility': return { filters: ['tool', ...verdicts, ...addon], canNameActor: true }
        case 'schedule':
        case 'fusion':
        case 'walk': return { filters: [], canNameActor: false }
      }
    case 'board_event':
    case 'turn_closed': return { filters: [], canNameActor: true }
    case 'group_all_idle':
    case 'schedule_tick':
    case 'fusion_settled':
    case 'fusion_degraded':
    case 'walk_answered':
    case 'walk_blocked':
    case 'walk_failed':
    case 'connector_message':
    case 'connector_answer':
    case 'owner_mention':
    case 'tool_input': return { filters: [], canNameActor: false }
  }
}
