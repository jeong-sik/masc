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

export interface PlanRequest {
  readonly runtimeId: string
  readonly plan: string
  readonly patchId: string
  readonly draftToml: string
  readonly expectedRevision: string | null
  readonly followUp?: {
    readonly history: readonly PlanExchange[]
    readonly proposalToml: string | null
  }
}

export interface PlanChangeIds {
  readonly added: readonly string[]
  readonly removed: readonly string[]
}

export type PlanAnswer =
  | { readonly kind: 'reply'; readonly message: string }
  | PlanChangeIds & {
      readonly kind: 'proposed'
      readonly explanation: string
      readonly note: string | null
      readonly toml: string
      readonly sincePrevious: PlanChangeIds | null
      readonly activationBlocked: string | null
    }

export interface PatchPlanner {
  readonly choices: (account: string, signal: AbortSignal) => Promise<Result<readonly PlanRuntime[], ApiError>>
  readonly ask: (account: string, request: PlanRequest, signal: AbortSignal) => Promise<Result<PlanAnswer, ApiError>>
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

function readChanges(row: Record<string, unknown>, base: 'draft' | 'previous'): PlanChangeIds {
  const ids = (field: string, seen: Set<string>) => expectRequiredArrayField(row, field, context).map((id) => {
    if (typeof id !== 'string' || !id.trim() || seen.has(id)) throw new Error('변경할 연결을 구별할 수 없습니다.')
    seen.add(id)
    return id
  })
  const seen = new Set<string>()
  const added = ids('added', seen)
  // Two proposals have independent provisional ids. A replacement can
  // legitimately remove cable-1 from one and add cable-1 to the other.
  const removed = ids('removed', base === 'draft' ? seen : new Set())
  if (!added.length && !removed.length) throw new Error('바뀐 연결이 없습니다.')
  return { added, removed }
}

export function readPlanAnswer(raw: unknown): PlanAnswer {
  const row = expectWireRecord(raw, context)
  const kind = required(row, 'kind')
  if (kind === 'reply') return { kind, message: required(row, 'message') }
  if (kind !== 'proposed') throw new Error('제안 형식을 확인할 수 없습니다.')
  return {
    kind, ...readChanges(row, 'draft'),
    sincePrevious: row.since_previous === null ? null : readChanges(expectWireRecord(row.since_previous, context), 'previous'),
    toml: required(row, 'toml'),
    explanation: required(row, 'explanation'),
    note: row.note === null ? null : required(row, 'note'),
    activationBlocked: row.activation_blocked === null ? null : required(row, 'activation_blocked'),
  }
}

const headers = (account: string) => ({ 'X-Masc-Expected-User-Id': account })

export const patchPlanner: PatchPlanner = {
  choices: (account, signal) => apiGet(`${path}/runtimes`, {
    headers: headers(account), signal, cache: 'no-store', decode: readPlanRuntimes,
  }),
  ask: (account, request, signal) => apiMutate('POST', path, {
    runtime_id: request.runtimeId,
    plan: request.plan,
    patch_id: request.patchId,
    draft_toml: request.draftToml,
    expected_revision: request.expectedRevision,
    ...(request.followUp && { follow_up: {
      history: request.followUp.history,
      proposal_toml: request.followUp.proposalToml,
    } }),
  }, { headers: headers(account), signal, decode: readPlanAnswer }),
}
