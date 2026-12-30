/** Personal turns run through the account API. The rack still reads the checked
 * document through patchbayDraft and saves through savePatch. */
import { apiGet, apiMutate, type ApiError } from '../core/transport'
import type { Result } from '../lib/result'
import { expectRequiredArrayField, expectRequiredStringField, expectWireRecord } from '../lib/wire-decode'

const path = '/api/v1/auth/patch-plans'
const context = '패치 연결 제안'

export interface PlanRuntime {
  readonly id: string
  readonly model: string
  readonly availability: 'available' | 'unsupported' | 'unavailable'
}

export interface PlanExchange {
  readonly request: string
  readonly answer: string
}

interface PlanBase {
  readonly runtimeId: string
  readonly patchId: string
  readonly draftToml: string
  readonly expectedRevision: string | null
}

export interface PlanRequest extends PlanBase {
  readonly plan: string
  readonly followUp?: {
    readonly history: readonly PlanExchange[]
    readonly proposalToml: string | null
  }
}

export interface PlanChangeIds {
  readonly added: readonly string[]
  readonly removed: readonly string[]
}

const inputs = ['task', 'verdict', 'work', 'check', 'member', 'goal', 'fixed', 'approval', 'member_approval'] as const

export interface PlanExample {
  readonly from: string
  readonly context: typeof inputs[number]
}

export function acceptsLinkedGoal(input: PlanExample['context'] | undefined): boolean {
  switch (input) {
    case 'task': case 'verdict': case 'work': case 'check':
    case 'approval': case 'member_approval': return true
    case 'fixed': case 'goal': case 'member': case undefined: return false
  }
}

export interface PlanSample {
  readonly from: string
  readonly actor: string | null
  /** The optional submitter of work on a workspace verdict. Its actor stays null. */
  readonly producer?: string
  /** Simulated approval only. No tool arguments or invocation. */
  readonly toolName?: string
  readonly goalId: string | null
}

export interface PlanReview extends PlanBase {
  readonly selectionToml: string
  readonly sample: PlanSample | null
}

export interface PlanLine { readonly id: string; readonly text: string }
type PlanLink = { readonly id: string } & (
  | { readonly sources: readonly string[] }
  | { readonly previousId: string }
)

const effects = [
  'wake', 'forward', 'refresh', 'act', 'panel', 'walk', 'gate_shut', 'gate_unread',
  'links_unread', 'no_member', 'quorum_short', 'unread', 'withheld', 'loop',
] as const
export interface PlanEffect {
  readonly kind: typeof effects[number]
  readonly cables: readonly string[]
}

export interface PlanDocument extends PlanChangeIds {
  readonly toml: string
  readonly activationBlocked: string | null
}

const skipReasons = [
  'actor_excluded', 'goal_mismatch', 'tool_mismatch', 'reference_missing', 'filter_mismatch', 'branch_mismatch',
] as const

export interface TrialSkip {
  readonly cable: string
  readonly reason: typeof skipReasons[number]
}

export interface TrialResult extends PlanSample {
  readonly effects: readonly PlanEffect[]
  /** Only the engine can explain a skip. Earlier responses may have none. */
  readonly skipped?: readonly TrialSkip[]
}

/** A broadcast can produce many effects per cable, but a skipped cable
 * has no effects and at most one explanation on this version. */
export function matchesTrial(trial: TrialResult, asked: PlanSample, ids: Pick<ReadonlySet<string>, 'has'>): boolean {
  if (trial.from !== asked.from || trial.actor !== asked.actor || trial.producer !== asked.producer
    || trial.toolName !== asked.toolName || trial.goalId !== asked.goalId) return false
  const seen = new Set<string>()
  for (const effect of trial.effects) {
    if (!effect.cables.length) return false
    for (const id of effect.cables) {
      if (!ids.has(id)) return false
      seen.add(id)
    }
  }
  for (const { cable } of trial.skipped ?? []) {
    if (!ids.has(cable) || seen.has(cable)) return false
    seen.add(cable)
  }
  return true
}

export interface ReviewedSelection extends PlanDocument {
  readonly sample: TrialResult | null
}

export interface DraftTrial extends Omit<PlanBase, 'runtimeId'> {
  readonly sample: PlanSample
  readonly context: PlanExample['context']
  readonly cableIds: ReadonlySet<string>
  /** Only the server reads the saved document. These ids validate its side of the response. */
  readonly beforeCableIds?: ReadonlySet<string>
}

export type Rehearsal =
  | { readonly kind: 'blocked'; readonly reason: string }
  | { readonly kind: 'compared'; readonly sample: TrialResult; readonly before: TrialResult }
  | { readonly kind: 'rehearsed'; readonly sample: TrialResult; readonly withoutGoal: TrialResult | null }

export type Rehearse = (account: string, request: DraftTrial, signal: AbortSignal) => Promise<Result<Rehearsal, ApiError>>

export type PlanAnswer =
  | { readonly kind: 'reply'; readonly message: string }
  | { readonly kind: 'restored'; readonly message: string }
  | PlanDocument & {
      readonly kind: 'proposed'
      readonly explanation: string
      readonly note: string | null
      readonly sincePrevious: PlanChangeIds | null
      readonly evidence: { readonly lines: readonly PlanLine[]; readonly links: readonly PlanLink[] }
      readonly examples: readonly PlanExample[]
    }

export interface PatchPlanner {
  readonly choices: (account: string, signal: AbortSignal) => Promise<Result<readonly PlanRuntime[], ApiError>>
  readonly ask: (account: string, request: PlanRequest, signal: AbortSignal) => Promise<Result<PlanAnswer, ApiError>>
  readonly review: (account: string, request: PlanReview, signal: AbortSignal) => Promise<Result<ReviewedSelection, ApiError>>
}

function required(row: Record<string, unknown>, field: string): string {
  const value = expectRequiredStringField(row, field, context)
  if (value.trim() === '') throw new Error(`비어 있는 응답 항목 · ${field}`)
  return value
}

export function readPlanRuntimes(raw: unknown): readonly PlanRuntime[] {
  const rows = expectRequiredArrayField(expectWireRecord(raw, context), 'runtimes', context)
  const seen = new Set<string>()
  return rows.map((item): PlanRuntime => {
    const row = expectWireRecord(item, context)
    const id = required(row, 'runtime_id')
    const availability = required(row, 'availability')
    if (seen.has(id) || (availability !== 'available' && availability !== 'unsupported' && availability !== 'unavailable')) {
      throw new Error('런타임과 사용 가능 여부를 확인할 수 없습니다.')
    }
    seen.add(id)
    return { id, model: required(row, 'model'), availability }
  })
}

function ids(row: Record<string, unknown>, field: string, seen = new Set<string>()): string[] {
  return expectRequiredArrayField(row, field, context).map(id => {
    if (typeof id !== 'string' || !id.trim() || seen.has(id)) throw new Error('참조한 항목을 구별할 수 없습니다.')
    seen.add(id)
    return id
  })
}

function readChanges(row: Record<string, unknown>, base: 'draft' | 'previous'): PlanChangeIds {
  const seen = new Set<string>()
  const added = ids(row, 'added', seen)
  // Two proposals have independent provisional ids. A replacement can
  // legitimately remove cable-1 from one and add cable-1 to the other.
  const removed = ids(row, 'removed', base === 'draft' ? seen : new Set())
  if (!added.length && !removed.length) throw new Error('바뀐 연결이 없습니다.')
  return { added, removed }
}

function documentOf(row: Record<string, unknown>): PlanDocument {
  return {
    ...readChanges(row, 'draft'), toml: required(row, 'toml'),
    activationBlocked: row.activation_blocked === null ? null : required(row, 'activation_blocked'),
  }
}

function rows<T>(row: Record<string, unknown>, field: string, read: (item: Record<string, unknown>) => T): T[] {
  return expectRequiredArrayField(row, field, context).map(value => read(expectWireRecord(value, context)))
}

function choice<T extends string>(options: readonly T[], key: string): T {
  const value = options.find(item => item === key)
  if (value === undefined) throw new Error('알 수 없는 사건 시험 항목입니다.')
  return value
}

function readEvidence(raw: unknown) {
  const row = expectWireRecord(raw, context)
  const lines = rows(row, 'lines', line => ({ id: required(line, 'id'), text: required(line, 'text') }))
  const links = rows<PlanLink>(row, 'links', link => {
    const id = required(link, 'id')
    if ('previous_id' in link && !('sources' in link)) return { id, previousId: required(link, 'previous_id') }
    if ('previous_id' in link) throw new Error('연결 근거가 서로 다릅니다.')
    return { id, sources: ids(link, 'sources') }
  })
  return { lines, links }
}

export function readPlanAnswer(raw: unknown): PlanAnswer {
  const row = expectWireRecord(raw, context)
  const kind = required(row, 'kind')
  if (kind === 'reply' || kind === 'restored') {
    if ('toml' in row) throw new Error('제안과 답변이 섞여 있어 이전 연결을 유지합니다.')
    return { kind, message: required(row, 'message') }
  }
  if (kind !== 'proposed') throw new Error('제안 형식을 확인할 수 없습니다.')
  return {
    kind, ...documentOf(row),
    evidence: readEvidence(row.evidence),
    examples: rows<PlanExample>(row, 'examples', item => ({
      from: required(item, 'from'),
      context: choice(inputs, required(item, 'context')),
    })),
    sincePrevious: row.since_previous === null ? null : readChanges(expectWireRecord(row.since_previous, context), 'previous'),
    explanation: required(row, 'explanation'),
    note: row.note === null ? null : required(row, 'note'),
  }
}

export function readReviewedSelection(raw: unknown): ReviewedSelection {
  const row = expectWireRecord(raw, context)
  if (row.kind !== 'checked') throw new Error('선택한 연결의 검사 결과가 없습니다.')
  const checked = documentOf(row)
  return { ...checked, sample: row.sample === null ? null : readSample(row.sample) }
}

function readSample(raw: unknown): TrialResult {
  const trial = expectWireRecord(raw, context)
  return {
    from: required(trial, 'from'),
    actor: trial.actor === null ? null : required(trial, 'actor'),
    ...('producer' in trial ? { producer: required(trial, 'producer') } : {}),
    ...('tool_name' in trial ? { toolName: required(trial, 'tool_name') } : {}),
    goalId: trial.goal_id === null ? null : required(trial, 'goal_id'),
    ...('skipped' in trial && { skipped: rows<TrialSkip>(trial, 'skipped', item => ({
      cable: required(item, 'cable'), reason: choice(skipReasons, required(item, 'reason')),
    })) }),
    effects: rows(trial, 'effects', effect => ({
      kind: choice(effects, required(effect, 'kind')), cables: ids(effect, 'cables'),
    })),
  }
}

/** A second decision changes either the document or the Goal, never both.
 * An absent decision is not evidence that a route did not fire. */
export function readRehearsal(raw: unknown, request: DraftTrial): Rehearsal {
  const row = expectWireRecord(raw, context)
  if (row.kind === 'blocked') return { kind: 'blocked', reason: required(row, 'reason') }
  const { sample: asked, beforeCableIds } = request
  const read = (value: unknown, goal: string | null, cableIds = request.cableIds) => {
    const trial = readSample(value)
    if (!matchesTrial(trial, { ...asked, goalId: goal }, cableIds)) {
      throw new Error('시험 결과의 사건 또는 연결이 요청한 버전과 다릅니다.')
    }
    return trial
  }
  if (beforeCableIds) {
    if (row.kind !== 'compared' || 'without_goal' in row) throw new Error('두 버전의 시험 결과가 필요합니다.')
    return { kind: 'compared', before: read(row.before, asked.goalId, beforeCableIds), sample: read(row.sample, asked.goalId) }
  }
  if (row.kind !== 'rehearsed' || 'before' in row) throw new Error('이 초안의 시험 결과를 확인할 수 없습니다.')
  const paired = asked.goalId !== null && acceptsLinkedGoal(request.context)
  if (!paired && row.without_goal !== null) throw new Error('요청하지 않은 비교 결과가 있습니다.')
  return { kind: 'rehearsed', sample: read(row.sample, asked.goalId),
    withoutGoal: paired ? read(row.without_goal, null) : null }
}

const baseFields = (request: PlanBase) => ({
  runtime_id: request.runtimeId, patch_id: request.patchId, draft_toml: request.draftToml,
  expected_revision: request.expectedRevision,
})

const headers = (account: string) => ({ 'X-Masc-Expected-User-Id': account })

const sampleFields = (sample: PlanSample) => ({
  from: sample.from, actor: sample.actor, ...(sample.producer && { producer: sample.producer }),
  ...(sample.toolName && { tool_name: sample.toolName }), goal_id: sample.goalId,
})

export const rehearseDraft: Rehearse = (account, request, signal) => apiMutate('POST', `${path}/rehearse`, {
  patch_id: request.patchId, draft_toml: request.draftToml,
  ...(request.beforeCableIds && { compare_saved: true }),
  expected_revision: request.expectedRevision, sample: sampleFields(request.sample),
}, { headers: headers(account), signal, decode: raw => readRehearsal(raw, request) })

export const patchPlanner: PatchPlanner = {
  choices: (account, signal) => apiGet(`${path}/runtimes`, {
    headers: headers(account), signal, cache: 'no-store', decode: readPlanRuntimes,
  }),
  ask: (account, request, signal) => apiMutate('POST', path, {
    ...baseFields(request), plan: request.plan,
    ...(request.followUp && { follow_up: {
      history: request.followUp.history,
      proposal_toml: request.followUp.proposalToml,
    } }),
  }, { headers: headers(account), signal, decode: readPlanAnswer }),
  review: (account, request, signal) => apiMutate('POST', `${path}/review`, {
    ...baseFields(request), selection_toml: request.selectionToml,
    ...(request.sample && { sample: sampleFields(request.sample) }),
  }, { headers: headers(account), signal, decode: readReviewedSelection }),
}
