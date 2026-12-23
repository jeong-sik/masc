/** What a plugin wrote down of its reviewers, and what the server calls for each of them now. */

import { isJsonRecord } from '../../lib/wire-decode'
import { say } from '../models/words'
import { callOperator, currentAdmin } from './addon-operator'
import type { RackModule } from './addon-rack'
import { decodePanel, manualRoles, RoleError, samePlan, type Admitted, type ReviewPanel, type ReviewPlan, type Voter } from './addon-role-plan'
import { isServingWorker, loadRuntimeResolved, type RuntimeResolvedPayload } from './types'

export { currentAdmin }

export function roleTarget(module: RackModule) {
  const { installationId, runId, instance, wiring } = module
  if (!module.declared || !module.enabled || !module.live || !installationId || !runId || module.workerHidden
    || module.application !== 'applied' || module.reasons.length || !instance || !isServingWorker(instance)
    || instance.run_id !== runId || !wiring?.ok || !wiring.value.exactOutputs.length) return null
  const outputs = wiring.value.exactOutputs
  const address = { instance_id: instance.instance_id, expected_incarnation: instance.incarnation }
  return { installationId, address, outputs, key: JSON.stringify([installationId, runId, address, module.sourceRevision, instance.revision, outputs]) }
}
export type RoleTarget = NonNullable<ReturnType<typeof roleTarget>>

/** The internal job that asks a seat. */
export const jobOf = ({ installationId }: RoleTarget, seat: string): string => `${installationId}/${seat}`

export interface RoleReading {
  readonly panel: ReviewPanel
  readonly admitted: Admitted
}

/** A plugin in one session. */
export interface Owner { readonly target: RoleTarget; readonly epoch: number }

/**
 * Nothing that is sent to a plugin is given up. When a request is cut off after the plugin has it, the server cannot say
 * what became of it, and stops the plugin. Whoever does not wait for the answer any more leaves it unread.
 */
const untilAnswered = () => new AbortController().signal

async function operator({ target, epoch }: Owner, body: Record<string, unknown>) {
  const result = await callOperator(epoch, untilAnswered(), target.address, body)
  if (!result) throw new RoleError(say('플러그인과 이어지지 않았습니다. 플러그인이 켜져 있는지 확인하세요.', 'The plugin did not answer. See whether it is running.'))
  return result
}

async function panelFor(owner: Owner, save?: { expected_revision: string; plan: ReviewPlan }): Promise<ReviewPanel> {
  if (!save) {
    const { schema } = await operator(owner, { mode: 'describe' })
    const tool = isJsonRecord(schema) && isJsonRecord(schema.properties) ? schema.properties.tool : undefined
    if (!isJsonRecord(tool) || !Array.isArray(tool.enum) || !tool.enum.includes('review_panel_v1')) {
      return manualRoles(owner.target.outputs)
    }
  }
  const reply = await operator(owner, { mode: 'invoke', arguments: {
    tool: 'review_panel_v1', arguments: save ? { operation: 'save', ...save } : { operation: 'read' },
  } })
  if (reply.status !== 'confirmed') {
    const why = isJsonRecord(reply.result) && typeof reply.result.message === 'string' ? ` ${reply.result.message}` : ''
    throw new RoleError(save
      ? say(`플러그인이 명단을 받지 않았습니다.${why}`, `The plugin did not take the list.${why}`)
      : say('플러그인이 검수자 명단을 알려 주지 않았습니다.', 'The plugin did not give its reviewers.'))
  }
  return decodePanel(reply.result, owner.target.outputs)
}

/** Titles for Patchbay signals do not require the model settings. */
export async function loadOutputLabels(owner: Owner): Promise<ReadonlyMap<string, string>> {
  return (await panelFor(owner)).outputs
}

function admittedIn(target: RoleTarget, { exact_lanes, runtimes }: RuntimeResolvedPayload): Admitted {
  if (exact_lanes.state !== 'read') {
    throw new RoleError(say('서버가 지금 부르는 모델을 읽지 못했습니다.', 'Could not read which models the server calls now.'))
  }
  const lanes = new Map(exact_lanes.lanes.map(({ id, runtime_ids }) => [id, runtime_ids]))
  const models = new Map(runtimes.map(({ id, model }) => [id, model]))
  const call = (id: string) => {
    const model = models.get(id)
    if (model === undefined) throw new RoleError(say('서버가 부르는 모델 하나를 알아보지 못했습니다.', 'One of the models the server calls is not known here.'))
    return { id, model }
  }
  return new Map(target.outputs.map((seat) => [seat, (lanes.get(jobOf(target, seat)) ?? []).map(call)]))
}

/** What the server calls for each seat now. */
export async function loadAdmitted(target: RoleTarget): Promise<Admitted> {
  const resolved = await loadRuntimeResolved(untilAnswered())
  if (!resolved.ok) throw new RoleError(say('서버가 지금 부르는 모델을 읽지 못했습니다.', 'Could not read which models the server calls now.'))
  return admittedIn(target, resolved.value)
}

export async function loadRoles(owner: Owner): Promise<RoleReading> {
  const [admitted, panel] = await Promise.all([loadAdmitted(owner.target), panelFor(owner)])
  return { panel, admitted }
}

/** Has the plugin write down who reviews in some roles, `null` for whoever the job calls. It refuses when somebody changed its lists meanwhile. */
export async function saveVoters(owner: Owner, read: ReviewPanel, lists: ReadonlyMap<string, readonly Voter[] | null>): Promise<void> {
  if (read.revision === null) throw new RoleError(say('이 플러그인은 검수자 명단을 두지 않습니다.', 'This plugin keeps no list of reviewers.'))
  const plan: Record<string, readonly Voter[]> = { ...read.plan }
  for (const [role, voters] of lists) {
    if (voters) plan[role] = voters
    else delete plan[role]
  }
  const panel = await panelFor(owner, { expected_revision: read.revision, plan })
  if (!samePlan(panel.plan, plan)) {
    throw new RoleError(say('플러그인이 다른 명단을 돌려줬습니다. 명단을 확인하세요.', 'The plugin gave back other reviewers. Check them.'))
  }
}
