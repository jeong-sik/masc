import { laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { makeAccount, makeCall, makeJob, makeOffer, makeService, makeSettings, makeStep } from '../../test-support/model-settings'
import { runtimeResolvedGqlBody } from '../../test-support/runtime-resolved-graphql'
import { stepBody, type Change } from '../models/changes'
import { accountsFor, accountsOfJob, type ModelJob, type ModelSettings, type ModelStep } from '../models/model-types'
import type { LaneAddonsPayload, RuntimeReviewModelStatus } from './types'

export const roles = [
  { id: 'outline', title: '설계 검수', images: false, task: '구성과 근거를 확인해요.' },
  { id: 'image', title: '그림 판독', images: true, task: '설명 없이 그림을 읽어요.' },
  { id: 'check', title: '사실 대조', images: true, task: '그림과 자료를 대조해요.' },
].map(r => ({ ...r, seats: [r.id, r.id + '_peer', r.id + '_third'] }))

export const installed: LaneAddonsPayload = {
  rows: [], coverage: [],
  configuration: { directory: 'addons', complete: true, issues: [], declarations: [{
    id: 'atlas', run_id: 'desk', source_path: 'atlas.toml', enabled: true, title: '공방', ui_category: null,
    application: { kind: 'applied', instance_id: 'worker' }, instance_id: 'worker', source_revision: 's1', desired_revision: 'd',
  }] },
  instances: [{
    instance_id: 'worker', incarnation: 'one', revision: 'v1', run_id: 'desk', addon_id: 'drafts', title: '공방',
    runtime_presence: 'live', stopping: false, phase: { kind: 'attached' }, action_schema: null,
    observation_seq: 0, rows_count: 0, binding: { sources: [] }, visibility: { kind: 'operator' },
    package: { outputs: { draft: {}, filed: {} },
      exact_outputs: Object.fromEntries(roles.flatMap(r => r.seats.map(s => [s, {}]))),
      exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' },
  }],
}

export const jobOf = (seat: string): string => `atlas/${seat}`
export const opus = makeStep('claude-code', 'claude-opus-5-6', { effort: 'high', ownAccounts: ['a', 'b'] })
export const sonnet = makeStep('claude-code', 'claude-sonnet-5-6', { effort: 'high', ownAccounts: ['a'] })
export const glm = makeStep('zai', 'glm-6', { ownAccounts: ['z'] })
const offer = (model: string, over: Parameters<typeof makeOffer>[1] = {}) => makeOffer(model, { takesImages: true, ...over })

/** Of the accounts, `off` is turned off. Nobody says whether `unsaid` takes images. */
const services = [
  makeService('claude-code', [makeAccount('a', 0), makeAccount('b', 1), makeAccount('off', 2, { enabled: false })], {
    offers: [offer('claude-opus-5-6'), offer('claude-sonnet-5-6')],
  }),
  makeService('antigravity', [makeAccount('g', 0)], {
    offers: ['gemini-4-neon-high', 'gemini-4-neon-medium', 'gemini-4-carbon-high'].map((model) => offer(model, { efforts: [] })),
  }),
  makeService('zai', [makeAccount('z', 0)], {
    kind: 'API', offers: [offer('glm-6', { efforts: [] }), offer('kimi-4', { efforts: [] }), offer('text-judge', { efforts: [], takesImages: false }), offer('unsaid', { efforts: [], takesImages: null })],
  }),
]

/** The models whose id can carry an effort, as the server lists them. */
const families = ['gemini-4-neon', 'gemini-4-carbon'].map((identity) => ({
  model_identity: identity, variant_model_ids: ['low', 'medium', 'high', 'xhigh'].map((effort) => `${identity}-${effort}`),
}))
const identityOf = (model: string): string =>
  families.find(({ variant_model_ids }) => variant_model_ids.includes(model))?.model_identity ?? model

/** The id of a runtime as the server spells it. `window` is the one an order states for itself. */
const idOf = (account: string, { model, effort, thinking, request }: ModelStep, window: number | null): string => `${account}.${[
  model,
  ...(effort ? [effort] : []),
  ...(typeof thinking === 'boolean' ? ['thinking', thinking] : []),
  ...(window === null ? [] : ['max-context', window]),
  ...request.flatMap(({ key, valueJson }) => [key, JSON.parse(valueJson) as unknown]),
].join('-')}`

/** What the server keeps and answers for one plugin with three roles, each asked through one job until more are added. */
export class Studio {
  settings: ModelSettings = makeSettings({ services })
  approval = 'initial'
  supportsPin = false
  singleMessageImages?: boolean = false
  plan: Record<string, unknown> = {}
  /** Which side was written, in order. */
  wrote: string[] = []
  sent: (readonly Change[])[] = []
  /** A list that is sent arrives once this is over. */
  gate?: Promise<void>
  /** The settings the server goes by, while it has not taken in the last ones. */
  inUse?: ModelSettings
  /** Whether the plugin was started again, and answers at another address. */
  isRestarted = false
  /** Why it takes no list. */
  refuses?: string
  /** Whether it writes a list down and the answer is lost. */
  isUnheard = false
  worker = installed
  legacy = false
  /** What the server says of a model as a reviewer, where that is not that it is one. */
  judged: Readonly<Record<string, RuntimeReviewModelStatus>> = {}
  /** The calls that orders of Keepers make beside the jobs, and what the server says of them. */
  inOrders: readonly { readonly account: string; readonly model: string; readonly status: RuntimeReviewModelStatus }[] = []
  /** Whether the server leaves out which names are one model. */
  omitsNames = false

  constructor() {
    this.give('outline', [opus], { maxOutputTokens: 32_768 }).give('image', [glm], { maxOutputTokens: 32_768 }).give('check', [glm])
  }

  give(seat: string, steps: readonly ModelStep[], over: Partial<ModelJob> = {}): this {
    const job = makeJob(jobOf(seat), steps.map((step) => ({
      ...step, calls: accountsFor(this.settings, step.service, step.ownAccounts).map(({ name, standing }) => makeCall(name, standing)),
    })), over)
    this.settings = { ...this.settings, jobs: [...this.settings.jobs.filter(({ name }) => name !== job.name), job] }
    return this
  }

  /** The calls the server makes for a seat, as the plugin has to write them down. */
  slots(seat: string): string[] {
    return this.calls(seat).map(({ id }) => id)
  }

  private calls(seat: string, settings = this.settings) {
    const job = settings.jobs.find(({ name }) => name === jobOf(seat))
    if (!job?.enabled) return []
    const window = job.followsDefault ? settings.orders.find(({ name }) => name === settings.defaultOrder)?.contextLimit ?? null : null
    return job.steps.flatMap((step) => {
      const { service, model, effort, ownAccounts } = step
      return accountsOfJob(settings, service, ownAccounts).map(({ name }) => ({
        id: idOf(name, step, window), provider_id: name, provider: name, model, declared_reasoning_effort: effort,
        review_model: { model_identity: identityOf(model), status: this.judged[model] },
        exact_slot_kind: service === 'zai' ? 'http' : 'cli', exact_body_deadline_missing: service !== 'zai',
      }))
    })
  }

  private resolved() {
    const seats = roles.flatMap((role) => role.seats)
    const runtimes = new Map(seats.flatMap((seat) => this.calls(seat, this.inUse)).map((runtime) => [runtime.id, runtime]))
    const { data: { runtimeResolved } } = runtimeResolvedGqlBody({
      review_model_catalog: { families },
      exact_lanes: { state: 'read', lanes: seats.map((seat) => ({ id: jobOf(seat), runtime_ids: this.calls(seat, this.inUse).map(({ id }) => id) })) },
      runtimes: [...runtimes.values(), ...this.inOrders.map(({ account, model, status }) => ({
        id: `${account}.${model}`, provider_id: account, provider: account, model, declared_reasoning_effort: null,
        review_model: { model_identity: identityOf(model), status },
      }))],
    })
    if (!this.omitsNames) return { data: { runtimeResolved } }
    const { reviewModelCatalog: _omitted, ...rest } = runtimeResolved
    return { data: { runtimeResolved: rest } }
  }

  private save(changes: readonly Change[]) {
    this.wrote.push('models')
    this.sent.push(changes)
    const undo = changes.map((change) => {
      if (change.change !== 'set_job') throw new Error(`unexpected change ${change.change}`)
      const before = this.settings.jobs.find(({ name }) => name === change.job)
      const steps = (change.steps ?? []).map(({ service, model, effort = null, thinking = null, accounts = null, request = {} }) => makeStep(service, model, {
        effort, thinking, ownAccounts: accounts, request: Object.entries(request).map(([key, value]) => ({ key, valueJson: JSON.stringify(value) })),
      }))
      const limit = change.max_output_tokens === undefined ? before?.maxOutputTokens ?? null : change.max_output_tokens
      this.give(change.job.slice(change.job.indexOf('/') + 1), steps, { enabled: before?.enabled ?? true, maxOutputTokens: limit })
      return { change: 'set_job', job: change.job, steps: before?.steps.map(stepBody) ?? null }
    })
    this.settings = { ...this.settings, revision: `${this.settings.revision}+` }
    return { ok: true, revision: this.settings.revision, undo, keys_left: [], warnings: [] }
  }

  private operate(body: Record<string, unknown>) {
    if (this.isRestarted || body.instance_id !== 'worker' || body.expected_incarnation !== 'one') throw new Error('wrong worker')
    if (body.mode === 'describe') return { schema: this.legacy ? null : { properties: { tool: { type: 'string', enum: ['review_panel_v1'] } } } }
    const cmd = body.arguments as { tool: string; arguments: Record<string, unknown> }
    if (cmd.tool !== 'review_panel_v1') throw new Error('unexpected operator command')
    if (cmd.arguments.operation === 'save') {
      this.wrote.push('panel')
      if (this.refuses) return { status: 'failed_before_effect', result: { code: 'refused', message: this.refuses } }
      if (cmd.arguments.expected_revision !== this.approval) {
        return { status: 'failed_before_effect', result: { code: 'stale_settings', message: '그 사이에 명단이 바뀌었습니다.' } }
      }
      this.approval += '1'
      this.plan = cmd.arguments.plan as Record<string, unknown>
      if (this.isUnheard) throw new TypeError('Failed to fetch')
    }
    const layout = roles.map(r => r.images ? { ...r, single_user_message: this.singleMessageImages } : r)
    return { status: 'confirmed', result: { protocol: 'masc.lane.review-panel.v1',
      roles: layout, ...(this.supportsPin ? { single_model_guard: true } : {}), outputs: { draft: '제작 시작', filed: '최종 승인' }, agreement: 'all', revision: this.approval, plan: this.plan } }
  }

  /** `null` for a request that is about something else. */
  deliver(pathname: string, operation: string, body: Record<string, unknown>): unknown {
    if (operation === 'modelsScreenQuery') return { data: { modelSettings: this.settings } }
    if (operation === 'RuntimeResolvedQuery') return this.resolved()
    if (operation === 'LaneAddonsRelayQuery') return laneAddonsRelayData(this.worker)
    if (pathname === '/api/v1/runtime/models') return this.save(body.changes as readonly Change[])
    return pathname === '/api/v1/lane-addons/operator' ? this.operate(body) : null
  }
}
