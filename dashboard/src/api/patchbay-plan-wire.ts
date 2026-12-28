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

export interface PlanExample {
  readonly from: string
  readonly context: 'task' | 'check' | 'goal' | 'fixed'
}

export interface PlanSample {
  readonly from: string
  readonly actor: string | null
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

export interface ReviewedSelection extends PlanDocument {
  readonly sample: (PlanSample & { readonly effects: readonly PlanEffect[] }) | null
}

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
      context: choice(['task', 'check', 'goal', 'fixed'], required(item, 'context')),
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
  if (row.sample === null) return { ...checked, sample: null }
  const trial = expectWireRecord(row.sample, context)
  return { ...checked, sample: {
    from: required(trial, 'from'),
    actor: trial.actor === null ? null : required(trial, 'actor'),
    goalId: trial.goal_id === null ? null : required(trial, 'goal_id'),
    effects: rows(trial, 'effects', effect => ({
      kind: choice(effects, required(effect, 'kind')), cables: ids(effect, 'cables'),
    })),
  } }
}

const baseFields = (request: PlanBase) => ({
  runtime_id: request.runtimeId, patch_id: request.patchId, draft_toml: request.draftToml,
  expected_revision: request.expectedRevision,
})

const headers = (account: string) => ({ 'X-Masc-Expected-User-Id': account })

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
    ...(request.sample && { sample: {
      from: request.sample.from, actor: request.sample.actor, goal_id: request.sample.goalId,
    } }),
  }, { headers: headers(account), signal, decode: readReviewedSelection }),
}
