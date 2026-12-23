import { parse } from 'smol-toml'
import { committedRuntimeTomlConfigFixture } from '../../lib/runtime-config-receipt.test-fixture'
import { laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { runtimeResolvedGqlBody } from '../../test-support/runtime-resolved-graphql'
import type { LaneAddonsPayload } from './types'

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
const path = 'config/runtime.toml'
const validation = { valid: true, schema_version: 1, current_schema_version: 1, forward_schema: false, issues: [] }
export const demoSource = `[runtime]
default = "other"
[providers.agy]
protocol = "acp"
driver = "antigravity"
[agy.configured]
max-concurrent = 1
[agy.neon]
[agy.carbon]
[agy.medium]
[runtime.assignments]
author = "author-lane"
[runtime.addon_exact_lanes.atlas.outline]
slots = ["a.opus","b.opus"]
max_output_tokens = 32768
[runtime.addon_exact_lanes.atlas.image]
slots = ["c.opus"]
max_output_tokens = 32768
[runtime.addon_exact_lanes.atlas.check]
slots = ["a.opus"]
max_output_tokens = 32768
`

const make = (id: string, model: string, effort: string | null = null) => ({
  id, model, provider_id: id.split('.')[0], provider: '연결 ' + id.split('.')[0]!.toUpperCase(),
  binding_table_key: id.startsWith('agy.') ? id.slice(4) : null,
  declared_reasoning_effort: effort, exact_slot_kind: id.startsWith('agy.') ? 'cli' : 'http',
  credential_state: id.startsWith('agy.') ? 'client_managed' : 'configured',
  exact_body_deadline_missing: id.startsWith('agy.'),
  supports_image_input: true, effective_max_context: 400000, max_output_tokens: 128000,
})
export const machines = [
  ...['a', 'b', 'c'].map(p => make(p + '.opus', 'claude-opus-5-6', 'max')),
  make('a.high', 'claude-opus-5-6', 'high'), make('d.sonnet', 'claude-sonnet-5-6', 'high'),
  make('agy.neon', 'gemini-4-neon-high'), make('agy.carbon', 'gemini-4-carbon-high'),
  make('agy.medium', 'gemini-4-neon-medium'), make('agy.other', 'gemini-4-other'),
  make('agy.configured', 'other-client'),
  { ...make('x.no_deadline', 'no-deadline'), exact_body_deadline_missing: true },
  { ...make('x.no_access', 'no-access'), credential_state: 'missing' },
  { ...make('x.text', 'text-judge'), supports_image_input: false },
  { ...make('x.small', 'small'), max_output_tokens: 4096 },
]

const KNOWN_EFFORTS = ['none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max', 'ultra'] as const
// Mirrors packages/agent_core/models.toml + config/model-services.toml for the
// test harness simulating server-side Runtime_resolved_view projection.
const SERVER_AGY_CATALOG: ReadonlyArray<{ readonly baseId: string; readonly accepted: readonly string[] }> = [
  { baseId: 'gemini-4-neon', accepted: ['low', 'medium', 'high', 'xhigh'] },
  { baseId: 'gemini-4-carbon', accepted: ['low', 'medium', 'high'] },
  { baseId: 'gemini-4-argon', accepted: ['low', 'medium', 'high'] },
  { baseId: 'gemini-4-hydrogen', accepted: ['low', 'medium', 'high', 'xhigh'] },
]
const SERVER_REVIEW_CATALOG = {
  families: SERVER_AGY_CATALOG.map(({ baseId }) => ({
    modelIdentity: baseId,
    variantModelIds: KNOWN_EFFORTS.map(e => `${baseId}-${e}`),
  })),
  unspecifiedModels: ['default', 'auto'],
}

function projectServerReviewModel(
  rt: Record<string, unknown>,
  agyProviders: ReadonlyMap<string, string | null>,
) {
  if (rt.review_model || rt.reviewModel) return rt
  const providerId = String(rt.provider_id ?? '')
  const model = String(rt.model ?? '').trim()
  const lower = model.toLowerCase()
  const isAntigravity = agyProviders.has(providerId)
  const declaredEffort = (rt.declared_reasoning_effort as string | null | undefined)
    ?? (isAntigravity ? agyProviders.get(providerId) ?? null : null)
  if (!model || lower === 'default' || lower === 'auto') {
    return {
      ...rt,
      review_model: {
        model_identity: lower,
        display_label: declaredEffort ? `${model} ${declaredEffort}` : model,
        effective_effort: declaredEffort,
        is_antigravity: isAntigravity,
        status: 'model_unspecified',
      },
    }
  }
  if (isAntigravity) {
    let matched: { baseId: string; accepted: readonly string[]; suffixEffort: string | null } | null = null
    for (const entry of SERVER_AGY_CATALOG) {
      if (lower === entry.baseId) {
        matched = { ...entry, suffixEffort: null }
        break
      }
      for (const eff of KNOWN_EFFORTS) {
        if (lower === `${entry.baseId}-${eff}`) {
          matched = { ...entry, suffixEffort: eff }
          break
        }
      }
      if (matched) break
    }
    if (!matched) {
      return {
        ...rt,
        review_model: {
          model_identity: lower,
          display_label: declaredEffort ? `${model} ${declaredEffort}` : model,
          effective_effort: declaredEffort,
          is_antigravity: true,
          status: 'model_unsupported',
        },
      }
    }
    const effective = matched.suffixEffort ?? declaredEffort
    const conflict = matched.suffixEffort !== null && declaredEffort !== null && matched.suffixEffort !== declaredEffort
    const accepted = effective === null || matched.accepted.includes(effective.toLowerCase())
    return {
      ...rt,
      review_model: {
        model_identity: matched.baseId,
        display_label: effective ? `${matched.baseId} ${effective}` : matched.baseId,
        effective_effort: effective,
        is_antigravity: true,
        status: conflict || !accepted ? 'effort_invalid' : 'eligible',
      },
    }
  }
  return {
    ...rt,
    review_model: {
      model_identity: lower,
      display_label: declaredEffort ? `${model} ${declaredEffort}` : model,
      effective_effort: declaredEffort,
      is_antigravity: false,
      status: 'eligible',
    },
  }
}

export class Studio {
  source = demoSource
  revision = 'b'.repeat(64)
  approval = 'initial'
  supportsPin = false
  singleMessageImages?: boolean
  plan: Record<string, unknown> = {}
  wrote: string[] = []
  unavailable = false
  rejectTeam = false
  warning = false
  loaded = true
  catalog = machines
  orderRuntimeIds: Record<string, string[]> = {}
  worker = installed
  legacy = false
  omitReviewCatalog = false
  deliver(pathname: string, operation: string, body: Record<string, unknown>) {
    if (operation === 'dashboardRuntimeConfigRawQuery') {
      return { data: { runtimeConfigRaw: { path, sourceRevision: this.revision, sourceText: this.source, matchesLoadedConfig: this.loaded } } }
    }
    if (operation === 'RuntimeResolvedQuery') {
      const doc = parse(this.unavailable ? demoSource : this.source) as unknown as {
        providers?: Record<string, { protocol?: string; driver?: string; effort?: string }>
        runtime: {addon_exact_lanes: {atlas: Record<string, { slots?: string[]; enabled?: boolean }>}}}
      const agyProviders = new Map<string, string | null>()
      for (const [id, p] of Object.entries(doc.providers ?? {})) {
        if (p?.protocol === 'acp' && p?.driver === 'antigravity') {
          agyProviders.set(id, typeof p.effort === 'string' ? p.effort : null)
        }
      }
      const lanes = Object.entries(doc.runtime.addon_exact_lanes.atlas).filter(([, value]) => value.enabled !== false).map(([key, value]) =>
        ({ id: 'atlas/' + key, runtime_ids: value.slots?.length ? value.slots : this.orderRuntimeIds[key] ?? [] }))
      const runtimes = this.catalog.map(rt => projectServerReviewModel(rt as Record<string, unknown>, agyProviders))
      const gql = runtimeResolvedGqlBody({
        config_path: path,
        exact_lanes: { state: 'read', lanes },
        runtimes,
        reviewModelCatalog: SERVER_REVIEW_CATALOG,
      })
      if (this.omitReviewCatalog) {
        const { reviewModelCatalog: _omitted, ...withoutCatalog } = gql.data.runtimeResolved
        return { data: { runtimeResolved: withoutCatalog } }
      }
      return gql
    }
    if (operation === 'LaneAddonsRelayQuery') return laneAddonsRelayData(this.worker)
    if (pathname === '/api/v1/lane-addons/operator') {
      if (body.instance_id !== 'worker' || body.expected_incarnation !== 'one') throw new Error('wrong worker')
      if (body.mode === 'describe') return { schema: this.legacy ? null : { properties: { tool: { type: 'string', enum: ['review_panel_v1'] } } } }
      const cmd = body.arguments as { tool: string; arguments: Record<string, unknown> }
      if (cmd.tool !== 'review_panel_v1') throw new Error('unexpected operator command')
      if (cmd.arguments.operation === 'save') {
        this.wrote.push('panel')
        if (this.rejectTeam || cmd.arguments.expected_revision !== this.approval) {
          return { status: 'failed_before_effect', result: { code: 'stale_settings' } }
        }
        this.approval += '1'
        this.plan = cmd.arguments.plan as Record<string, unknown>
      }
      const layout = roles.map(r => r.images ? { ...r, single_user_message: this.singleMessageImages } : r)
      return { status: 'confirmed', result: { protocol: 'masc.lane.review-panel.v1',
        roles: layout, ...(this.supportsPin ? { single_model_guard: true } : {}), outputs: { draft: '제작 시작', filed: '최종 승인' }, agreement: 'all', revision: this.approval, plan: this.plan } }
    }
    if (pathname === '/api/v1/runtime/config/raw/preview') {
      return { ok: true, validation, can_save: true, runtime_validation: null, exact_output_warnings: this.warning ? ['incomplete'] : [] }
    }
    if (pathname === '/api/v1/runtime/config/raw') {
      if (this.revision !== body.expected_source_revision || path !== body.expected_source_path) throw new Error('wrong revision')
      this.wrote.push('runtime')
      this.source = String(body.source_text)
      const saved = committedRuntimeTomlConfigFixture({ ok: true, path, file_name: 'runtime.toml', source_text: this.source,
        provider_protocols: [{ protocol: 'messages-http', transport: 'endpoint', semantics: 'http_provider',
          credential_policy: 'optional', provider_fields: [], required_provider_fields: [] }] })
      this.revision = saved.source_revision
      return saved
    }
    throw new Error('unhandled test request ' + pathname + ' ' + operation)
  }
}
