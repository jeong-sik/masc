import { signal } from '@preact/signals-react'
import { sessionEpoch } from '../../core/auth'
import type { ApiError } from '../../core/transport'
import { isRecord } from '../../lib/type-guards'

export type RetractionRecovery =
  | { readonly kind: 'append_unconfirmed' }
  | { readonly kind: 'snapshot_pending'; readonly revision: number; readonly commitSeq: number }

const shared = [
  'ok', 'code', 'unwritable', 'keeper', 'plan_id', 'effect_disposition', 'what_committed',
]

function positive(value: unknown): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value > 0
}

// The status alone carries no evidence. `own` names the fields only this
// write's receipt has, and `namesFact` holds them to the fact it was sent for.
function readRecovery(
  error: ApiError, keeper: string, planId: string,
  own: readonly string[], namesFact: (row: Record<string, unknown>) => boolean,
): RetractionRecovery | null {
  const row = error.body
  if (error.kind !== 'server' || error.status !== 503 || !isRecord(row)
    || row.ok !== false || row.code !== 'memory_unwritable'
    || row.keeper !== keeper || row.plan_id !== planId || !namesFact(row)
    || typeof row.what_committed !== 'string' || row.what_committed.trim() === '') return null
  const common = [...shared, ...own]
  const exact = (names: readonly string[]) =>
    names.length === Object.keys(row).length && names.every(key => Object.hasOwn(row, key))
  if (row.unwritable === 'append_unconfirmed' && row.effect_disposition === 'effect_outcome_unknown'
    && exact(common)) return { kind: 'append_unconfirmed' }
  if (row.unwritable === 'snapshot_pending' && row.effect_disposition === 'proven_post_effect'
    && exact([...common, 'commit_seq', 'revision']) && positive(row.commit_seq) && positive(row.revision)) {
    return { kind: 'snapshot_pending', revision: row.revision, commitSeq: row.commit_seq }
  }
  return null
}

// Both retraction forms post a single fact.
export function readRetractionRecovery(
  error: ApiError, keeper: string, planId: string, memoryId: string,
): RetractionRecovery | null {
  return readRecovery(error, keeper, planId, ['stopped_at_memory_id', 'retractions'], row =>
    row.stopped_at_memory_id === memoryId && Array.isArray(row.retractions) && row.retractions.length === 0)
}

export function readCorrectionRecovery(
  error: ApiError, keeper: string, planId: string, memoryId: string,
): RetractionRecovery | null {
  return readRecovery(error, keeper, planId, ['memory_id'], row => row.memory_id === memoryId)
}

// One receipt stands for a retraction or a correction.
export function recoveryMessage(receipt: RetractionRecovery): string {
  return receipt.kind === 'snapshot_pending'
    ? `저널 ${receipt.commitSeq}에 변경이 기록됐습니다. 같은 요청을 다시 보내지 마세요. 스냅샷 버전 ${receipt.revision} 복구 후 다시 읽으세요.`
    : '변경이 기록됐는지 확인하지 못했습니다. 저장소를 복구한 뒤 저널에서 결과를 확인하세요.'
}

// The two forms have separate GETs. Refreshing one cannot make the other
// form's cached selection current. Keep only the receipt, never the fact.
type View = 'personal' | 'ordinary'

// A POST belongs to the session, even if the submitting tab unmounts.
// Claim synchronously, then install recovery evidence before releasing.
// A correction writes to the same Memory, so it takes the same ticket.
const inFlight = signal<ReadonlyMap<string, symbol>>(new Map())

export function retractionInFlight(keeper: string) {
  return inFlight.value.has(keeper)
}

export function startRetraction(keeper: string, view: View) {
  if (inFlight.peek().has(keeper) || pending[view].peek().has(keeper)) return null
  const ticket = Symbol()
  inFlight.value = new Map(inFlight.peek()).set(keeper, ticket)
  return (receipt?: RetractionRecovery) => {
    if (inFlight.peek().get(keeper) !== ticket) return false
    if (receipt) requireRecovery(keeper, receipt)
    const next = new Map(inFlight.peek())
    if (next.get(keeper) !== ticket) return false
    next.delete(keeper)
    inFlight.value = next
    return true
  }
}

const pending = {
  personal: signal<ReadonlyMap<string, RetractionRecovery>>(new Map()),
  ordinary: signal<ReadonlyMap<string, RetractionRecovery>>(new Map()),
}
sessionEpoch.subscribe(() => {
  inFlight.value = new Map()
  pending.personal.value = new Map()
  pending.ordinary.value = new Map()
})

export function requireRecovery(keeper: string, receipt: RetractionRecovery) {
  for (const view of Object.values(pending)) {
    view.value = new Map(view.peek()).set(keeper, receipt)
  }
}

export function pendingRecovery(keeper: string, view: View) {
  return pending[view].value.get(keeper)
}

// Called only on an explicit operator read after checking the journal.
// A new receipt or a different session invalidates an in-flight refresh.
export function recoveryRead(keeper: string, view: View, receipt: RetractionRecovery, revision: number) {
  const current = pending[view].peek()
  if (current.get(keeper) !== receipt || !Number.isSafeInteger(revision) || revision < 0
    || (receipt.kind === 'snapshot_pending' && revision < receipt.revision)) return false
  const next = new Map(current)
  next.delete(keeper)
  pending[view].value = next
  return true
}
