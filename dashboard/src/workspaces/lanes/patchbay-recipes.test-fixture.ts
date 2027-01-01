import { exampleSignals as events } from './patchbay-example-signals'
import { outJack } from '../../lib/patchbay-address'
import { parseOutJack } from '../../patchbay/patchbay-model'
import type { Signal } from './recipes/catalog'
import { indexPorts } from './recipes/ports'

const output = (owner: string) => (name: string) => outJack(owner, name)
const board = output('board:requests')
const task = output('domain:tasks')
const verdict = output('domain:verifier')
const goal = output('goal:pilot')
const team = output('group:builders')

// The fixture states which event should ring each signal. Never use the
// production classifier to choose the input for testing that classifier.
export const exampleOutput: Readonly<Record<Signal, string>> = {
  post: board('post_published'), comment: board('comment_published'), vote: board('upvoted'),
  create: task('task_created'), submit: task('task_submitted'), claim: task('task_claimed'),
  start: task('task_started'), done: task('task_done'), cancel: task('task_cancelled'),
  pass: verdict('verdict_approved'), reject: verdict('verdict_rejected'), stalled: verdict('verdict_stopped'),
  measured: goal('measured'), criteria: goal('criterion_reviewed'), executing: goal('executing'), verifying: goal('verifying'),
  confirm: goal('awaiting_confirmation'), block: goal('blocked'), complete: goal('completed'),
  paused: goal('paused'), dropped: goal('dropped'),
  ask: team('approval_requested'), allow: team('approval_approved'), deny: team('approval_rejected'),
  checked: team('check_passed'), failed: team('check_failed'), stopped: team('check_stopped'),
  invalid: team('check_invalid'), idle: team('all_idle'), turn: team('turn_closed'),
  success: outJack('tool:masc_transition', 'succeeded'), error: outJack('tool:masc_lane_act', 'failed'),
  reviews: outJack('addon:contracts/joint-review', 'review_state'),
  lineage: outJack('addon:knowledge/sources', 'lineage_state'),
  output: outJack('addon:work/export', 'received'), acted: outJack('addon:work/export', 'action_completed:report'),
}

export function recipePorts(keepers: readonly string[]) {
  const offer = (type: keyof typeof events, ...jacks: string[]) =>
    jacks.map(jack => ({ jack, produced: true, signalCases: [events[type]] }))
  const e = exampleOutput
  const outJacks = [
    ...offer('task', e.create, e.claim, e.start, e.done, e.cancel),
    ...offer('submission', e.submit),
    { jack: verdict('all'), produced: true, signalCases: [events.accepted, events.rejected] },
    ...offer('accepted', e.pass),
    ...offer('rejected', e.reject, e.stalled),
    ...offer('goal', e.measured, e.executing, e.verifying, e.confirm, e.block, e.complete, e.paused, e.dropped),
    ...offer('criterion', e.criteria),
    ...offer('board', e.post, e.comment, e.vote),
    ...offer('approval', e.ask, e.allow, e.deny),
    ...offer('check', e.checked, e.failed, e.stopped, e.invalid),
    ...offer('idle', e.idle), ...offer('turn', e.turn),
    ...offer('tool', e.success, e.error),
    ...offer('publication', e.reviews, e.lineage, e.output, e.acted),
  ]
  return indexPorts({
    templates: [], refusedGroups: [], configuredKeeperNames: ['sender', 'ready', 'busy', ...keepers],
    groups: [{
      id: 'builders', name: 'Builders', description: '', instructions: '', requiredIdentities: [], goals: [],
      members: [{ name: 'sender', status: 'BUSY' }, { name: 'ready', status: 'IDLE' }, { name: 'busy', status: 'BUSY' }],
      outJacks: outJacks.filter(item => parseOutJack(item.jack)?.owner.kind === 'group'), checkRuns: null,
      checks: [{ name: 'qa', runner: null, harnessSha256: null, timeoutSec: null, argv: ['check'], steps: ['page'] }],
    }],
    outJacks,
  })
}
