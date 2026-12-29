import { outJack } from '../../lib/patchbay-address'
import { indexPorts } from './recipes/ports'

// Exactly one concrete output per suggested signal. The group has one
// member so that its approval events really originate there. Nothing is installed.
export function recipePorts(keepers: readonly string[]) {
  const offer = (address: string, ...names: string[]) => names.map(port => ({ jack: outJack(address, port), produced: true }))
  const outputs = offer('group:builders', 'all_idle', 'check_passed', 'check_failed', 'check_stopped', 'check_invalid',
    'approval_requested', 'approval_approved', 'approval_rejected')
  return indexPorts({
    templates: [], configuredKeeperNames: ['sender', ...keepers],
    groups: [{
      id: 'builders', name: 'Builders', description: '', instructions: '', requiredIdentities: [], goals: [],
      members: [{ name: 'sender', status: 'IDLE' }], outJacks: outputs, checkRuns: null,
      checks: [{ name: 'qa', runner: null, harnessSha256: null, timeoutSec: null, argv: ['check'], steps: ['page'] }],
    }],
    outJacks: [
      ...outputs,
      ...offer('board:requests', 'post_published', 'comment_published', 'upvoted'),
      ...offer('domain:tasks', 'task_created', 'task_submitted', 'task_done', 'task_cancelled'),
      ...offer('domain:verifier', 'all', 'verdict_approved', 'verdict_rejected', 'verdict_stopped'),
      ...offer('goal:pilot', 'executing', 'blocked', 'completed', 'criterion_reviewed', 'awaiting_confirmation'),
      ...offer('tool:masc_lane_act', 'failed'),
      ...offer('tool:masc_transition', 'succeeded'),
      ...offer('addon:contracts/joint-review', 'review_state'),
      ...offer('addon:work/export', 'received', 'action_completed:report'),
    ],
  })
}
