/** What a plugin wrote down of its reviewers, and what the server calls for each of them now. */

import { resourceCache } from '../../core/resource-cache'
import { isJsonRecord } from '../../lib/wire-decode'
import { say } from '../models/words'
import { callOperator, currentAdmin } from './addon-operator'
import type { RackModule } from './addon-rack'
import {
  buildModelIdentityIndex, callKey, decodePanel, manualRoles, RoleError, samePlan,
  type Admitted, type Called, type ModelNames, type ReviewPanel, type ReviewPlan, type Unfit, type Voter,
} from './addon-role-plan'
import {
  isServingWorker, loadRuntimeResolved, RUNTIME_RESOLVED_KEY, RUNTIME_RESOLVED_NOTICES, RUNTIME_RESOLVED_TTL_MS,
  type RuntimeResolution, type RuntimeResolvedPayload,
} from './types'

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

export interface RoleReading extends Called {
  readonly panel: ReviewPanel
}

/** A plugin in one session. */
export interface Owner { readonly target: RoleTarget; readonly epoch: number }

/**
 * Nothing that is sent to a plugin is given up. When a request is cut off after the plugin has it, the server cannot say
 * what became of it, and stops the plugin. Whoever does not wait for the answer any more leaves it unread.
 */
const untilAnswered = () => new AbortController().signal

const unread = () => new RoleError(say('서버가 지금 부르는 모델을 읽지 못했습니다.', 'Could not read which models the server calls now.'))

async function operator({ target, epoch }: Owner, body: Record<string, unknown>) {
  const result = await callOperator(epoch, untilAnswered(), target.address, body)
  if (!result) throw new RoleError(say('플러그인과 이어지지 않았습니다. 플러그인이 켜져 있는지 확인하세요.', 'The plugin did not answer. See whether it is running.'))
  return result
}

/** What the plugin answered, or `null` from an older one that keeps no list. */
async function askPanel(owner: Owner, save?: { expected_revision: string; plan: ReviewPlan }): Promise<{ readonly result: unknown } | null> {
  if (!save) {
    const { schema } = await operator(owner, { mode: 'describe' })
    const tool = isJsonRecord(schema) && isJsonRecord(schema.properties) ? schema.properties.tool : undefined
    if (!isJsonRecord(tool) || !Array.isArray(tool.enum) || !tool.enum.includes('review_panel_v1')) {
      return null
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
  return { result: reply.result }
}

const panelOf = ({ target }: Owner, answer: { readonly result: unknown } | null, names: ModelNames): ReviewPanel =>
  (answer ? decodePanel(answer.result, target.outputs, names) : manualRoles(target.outputs))

function namesIn({ review_model_catalog, runtimes }: RuntimeResolvedPayload): ModelNames {
  if (!review_model_catalog) throw unread()
  return {
    identities: buildModelIdentityIndex(review_model_catalog.families, runtimes),
    unspecified: new Set(review_model_catalog.unspecified_models.map((model) => model.trim().toLowerCase())),
  }
}

/** Titles for Patchbay signals do not require the model settings. */
export async function loadOutputLabels(owner: Owner): Promise<ReadonlyMap<string, string>> {
  const [answer, resolved] = await Promise.all([
    askPanel(owner),
    resourceCache.fetch<RuntimeResolvedPayload>(RUNTIME_RESOLVED_KEY, loadRuntimeResolved, {
      ttlMs: RUNTIME_RESOLVED_TTL_MS, topics: RUNTIME_RESOLVED_NOTICES, reason: 'mount',
    }),
  ])
  if (resolved.kind !== 'value') throw unread()
  return panelOf(owner, answer, namesIn(resolved.data)).outputs
}

/** The server's own word. A name that leaves the model open is known by the name, before anything calls it. */
function unfitAs({ review_model }: RuntimeResolution): Unfit | null {
  const status = review_model?.status
  return status === 'model_unsupported' || status === 'effort_invalid' ? status : null
}

const unfitIn = ({ runtimes }: RuntimeResolvedPayload): Called['unfit'] => new Map(runtimes.flatMap((runtime) => {
  const unfit = unfitAs(runtime)
  return unfit === null ? [] : [[callKey(runtime.provider_id, runtime.model, runtime.declared_reasoning_effort), unfit] as const]
}))

function admittedIn(target: RoleTarget, { exact_lanes, runtimes }: RuntimeResolvedPayload): Admitted {
  if (exact_lanes.state !== 'read') throw unread()
  const lanes = new Map(exact_lanes.lanes.map(({ id, runtime_ids }) => [id, runtime_ids]))
  const known = new Map(runtimes.map((runtime) => [runtime.id, runtime]))
  const call = (id: string) => {
    const runtime = known.get(id)
    if (runtime === undefined) throw new RoleError(say('서버가 부르는 모델 하나를 알아보지 못했습니다.', 'One of the models the server calls is not known here.'))
    return { model: runtime.model, unfit: unfitAs(runtime) }
  }
  return new Map(target.outputs.map((seat) => [seat, (lanes.get(jobOf(target, seat)) ?? []).map(call)]))
}

/** What the server calls for each seat now. */
export async function loadCalled(target: RoleTarget): Promise<Called> {
  const resolved = await loadRuntimeResolved(untilAnswered())
  if (!resolved.ok) throw unread()
  return { admitted: admittedIn(target, resolved.value), unfit: unfitIn(resolved.value), names: namesIn(resolved.value) }
}

export async function loadRoles(owner: Owner): Promise<RoleReading> {
  const [called, answer] = await Promise.all([loadCalled(owner.target), askPanel(owner)])
  return { ...called, panel: panelOf(owner, answer, called.names) }
}

/** Has the plugin write down who reviews in some roles, `null` for whoever the job calls. It refuses when somebody changed its lists meanwhile. */
export async function saveVoters(owner: Owner, { panel: read, names }: RoleReading, lists: ReadonlyMap<string, readonly Voter[] | null>): Promise<void> {
  if (read.revision === null) throw new RoleError(say('이 플러그인은 검수자 명단을 두지 않습니다.', 'This plugin keeps no list of reviewers.'))
  const plan: Record<string, readonly Voter[]> = { ...read.plan }
  for (const [role, voters] of lists) {
    if (voters) plan[role] = voters
    else delete plan[role]
  }
  const panel = panelOf(owner, await askPanel(owner, { expected_revision: read.revision, plan }), names)
  if (panel.unreadable || !samePlan(panel.plan, plan)) {
    throw new RoleError(say('플러그인이 다른 명단을 돌려줬습니다. 명단을 확인하세요.', 'The plugin gave back other reviewers. Check them.'))
  }
}
