/** A fictional teaching workspace shared by the Dashboard and the offline example.
 * Do not use this roster as a fallback for live ports. */
import { moduleAddrKey, outJack } from '../../../lib/patchbay-address'
import type { PatchbayGroup, SignalFields } from '../../../patchbay/patchbay-model'
import { exampleSignals as events } from '../patchbay-example-signals'
import type { Inventory } from './ports'

export const exampleGoal = 'rollout'
const groups: PatchbayGroup[] = [
  { id: 'legal', name: '법무', goals: [exampleGoal] },
  { id: 'finance', name: '재무', goals: [exampleGoal] },
  { id: 'qa', name: '품질 검수', checks: [{ name: 'quality', runner: null, harnessSha256: null,
    timeoutSec: null, argv: ['check'], steps: ['evidence'] }] },
  { id: 'ops', name: '운영' },
].map(({ id, name, goals = [], checks = [] }) => ({
  id, name, instructions: '', description: '', goals, requiredIdentities: [],
  members: [{ name: `${id}-desk`, status: 'IDLE' }, { name: `${id}-lead`, status: 'BUSY' }],
  checks, outJacks: [], checkRuns: null,
}))
const goal = moduleAddrKey({ kind: 'goal', id: exampleGoal })
const offer = (signal: SignalFields | readonly SignalFields[], address: string, ...ports: string[]) =>
  ports.map(port => ({ jack: outJack(address, port), produced: true, signalCases: 'filters' in signal ? [signal] : signal }))
const keepers = ['coordinator', 'auditor', ...groups.flatMap(g => g.members.map(m => m.name))]
export const exampleInventory: Inventory = {
  groups, refusedGroups: [], templates: [],
  configuredKeeperNames: keepers,
  outJacks: [
    ...offer(events.board, 'board:requests', 'post_published', 'comment_published', 'upvoted'),
    ...offer(events.task, 'domain:tasks', 'task_created', 'task_claimed', 'task_started', 'task_done', 'task_cancelled'),
    ...offer(events.submission, 'domain:tasks', 'task_submitted'),
    ...groups.flatMap(group => offer(events.submission, `group:${group.id}`, 'task_submitted')),
    ...keepers.flatMap(name => offer(events.submission, `keeper:${name}`, 'task_submitted')),
    ...offer([events.accepted, events.rejected], 'domain:verifier', 'all'),
    ...offer(events.accepted, 'domain:verifier', 'verdict_approved'),
    ...offer(events.rejected, 'domain:verifier', 'verdict_rejected', 'verdict_stopped'),
    ...offer(events.criterion, goal, 'criterion_reviewed'),
    ...offer(events.goal, goal, 'measured', 'executing', 'verifying', 'paused', 'dropped', 'awaiting_confirmation', 'blocked', 'completed'),
    ...offer(events.turn, 'keeper:coordinator', 'turn_closed'),
    ...offer(events.check, 'group:qa', 'check_passed', 'check_failed', 'check_stopped', 'check_invalid'),
    ...offer(events.approval, 'group:ops', 'approval_requested', 'approval_approved', 'approval_rejected'),
    ...offer(events.idle, 'group:ops', 'all_idle'),
    ...offer(events.tool, 'tool:masc_lane_act', 'succeeded', 'failed'),
    ...offer(events.publication, 'addon:contracts/joint-review', 'review_state'),
    ...offer(events.publication, 'addon:knowledge/sources', 'lineage_state'),
    ...offer(events.publication, 'addon:operations/incoming', 'received', 'action_completed:report'),
  ],
}
