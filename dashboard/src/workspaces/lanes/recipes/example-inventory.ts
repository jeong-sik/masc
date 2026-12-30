/** A fictional teaching workspace shared by the Dashboard and the offline example.
 * Do not use this roster as a fallback for live ports. */
import { outJack } from '../../../lib/patchbay-address'
import type { PatchbayGroup } from '../../../patchbay/patchbay-model'
import type { Inventory } from './ports'

const groups: PatchbayGroup[] = [
  { id: 'legal', name: '법무' }, { id: 'finance', name: '재무' },
  { id: 'qa', name: '품질 검수' }, { id: 'ops', name: '운영' },
].map(({ id, name }) => ({
  id, name, instructions: '', description: '', goals: id === 'legal' || id === 'finance' ? ['rollout'] : [], requiredIdentities: [],
  members: [{ name: `${id}-desk`, status: 'IDLE' }, { name: `${id}-lead`, status: 'BUSY' }],
  checks: id === 'qa' ? [{ name: 'quality', runner: null, harnessSha256: null,
    timeoutSec: null, argv: ['check'], steps: ['evidence'] }] : [],
  outJacks: [], checkRuns: null,
}))
const offer = (address: string, ...ports: string[]) => ports.map(port => ({ jack: outJack(address, port), produced: true }))
const keepers = ['coordinator', 'auditor', ...groups.flatMap(g => g.members.map(m => m.name))]
export const exampleInventory: Inventory = {
  groups, templates: [],
  configuredKeeperNames: keepers,
  outJacks: [
    ...offer('board:requests', 'post_published', 'comment_published', 'upvoted'),
    ...offer('domain:tasks', 'task_created', 'task_claimed', 'task_started', 'task_submitted', 'task_done', 'task_cancelled'),
    ...groups.flatMap(group => offer(`group:${group.id}`, 'task_submitted')),
    ...keepers.flatMap(name => offer(`keeper:${name}`, 'task_submitted')),
    ...offer('domain:verifier', 'all', 'verdict_approved', 'verdict_rejected', 'verdict_stopped'),
    ...offer('goal:rollout', 'criterion_reviewed', 'executing', 'verifying', 'paused', 'dropped', 'awaiting_confirmation', 'blocked', 'completed'),
    ...offer('keeper:coordinator', 'turn_closed'),
    ...offer('group:qa', 'check_passed', 'check_failed', 'check_stopped', 'check_invalid'),
    ...offer('group:ops', 'approval_requested', 'approval_approved', 'approval_rejected', 'all_idle'),
    ...offer('tool:masc_lane_act', 'succeeded', 'failed'),
    ...offer('addon:contracts/joint-review', 'review_state'),
    ...offer('addon:knowledge/sources', 'lineage_state'),
    ...offer('addon:operations/incoming', 'received', 'action_completed:report'),
  ],
}
