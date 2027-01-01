/** What a person does to the facts a Keeper remembers: retractions and corrections. */

import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { err, type Result } from '../../lib/result'
import {
  readCorrectionRecovery, readRetractionRecovery, recoveryMessage, type RetractionRecovery,
} from './keeper-retraction-recovery'
import { type ApiError, apiMutate } from '../../core/transport'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { randomUuid } from '../../lib/uuid'
import { isRecord } from '../../lib/type-guards'
import { ordinaryMemoryIdPattern } from './keeper-memory-postcards-api'

// A confirmed edit stays confirmed if an older server has no observation.
// Only the writer can say a summary was retained in that same commit.
function retainedSummary(row: Record<string, unknown>): boolean | null {
  return typeof row.working_state_retained === 'boolean' ? row.working_state_retained : null
}

type Correction = { readonly plan_id: string; readonly memory_id: string; readonly claim: string }

function only(row: Record<string, unknown>, names: readonly string[]): boolean {
  return Object.keys(row).every(key => names.includes(key))
}

const effectFields = ['revision', 'removed_memory_ids', 'support_invalidations', 'working_state_retained']
const correctionFields = ['ok', 'keeper', 'plan_id', 'memory_id', 'corrected_memory_id', 'outcome']
const memoryId = (id: unknown): id is string => typeof id === 'string' && id !== '' && id.trim() === id

/** The writer removes the original plus each derived fact that lost support.
 * A missing premise can predate this edit, so it need not be a new removal. */
function removalCount(row: Record<string, unknown>, original: string, replacement?: string): number | null {
  const { revision, removed_memory_ids: removed, support_invalidations: lost } = row
  if (typeof revision !== 'number' || !Number.isSafeInteger(revision) || revision <= 0
    || !Array.isArray(removed) || !removed.every(memoryId) || !Array.isArray(lost)) return null
  const pending = new Set<string>(removed)
  if (pending.size !== removed.length || !pending.delete(original) || (replacement && pending.has(replacement))) return null
  for (const loss of lost) {
    if (!isRecord(loss) || !only(loss, ['memory_id', 'missing_premise_ids'])
      || !memoryId(loss.memory_id) || !pending.delete(loss.memory_id)) return null
    const missing = loss.missing_premise_ids
    if (!Array.isArray(missing) || !missing.length || !missing.every(memoryId) || new Set(missing).size !== missing.length) return null
  }
  return pending.size === 0 ? lost.length : null
}

/** Only a complete ordinary replacement receipt identifies a committed
 * target when the log no longer contains the request arguments. */
export function recordedReplacementTarget(row: unknown): string | undefined {
  if (!isRecord(row) || row.ok !== true || row.error_kind !== ''
    || row.outcome !== 'persisted_current_snapshot' || row.store !== 'current_memory_snapshot'
    || row.rows_written !== 1 || (row.identity_disposition !== 'inserted' && row.identity_disposition !== 'reobserved')
    || '_truncated' in row) return undefined
  const before = row.superseded_memory_id
  const after = row.memory_id
  if (typeof before !== 'string' || !ordinaryMemoryIdPattern.test(before)
    || typeof after !== 'string' || !ordinaryMemoryIdPattern.test(after) || before === after
    || removalCount(row, before, after) === null) return undefined
  return before
}

/** Ordinary memory IDs are the SHA-256 of the exact UTF-8 claim in the request. */
async function correctedId(claim: string): Promise<string | null> {
  try {
    const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(claim))
    return 'sha256:' + Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, '0')).join('')
  } catch {
    return null
  }
}

type MemoryRetractionReceipt =
  | { readonly memoryId: string; readonly outcome: 'not_current' }
  | { readonly memoryId: string; readonly outcome: 'retracted'; readonly workingStateRetained: boolean | null }

export async function postKeeperMemoryRetractions(
  keeper: string,
  retractions: readonly { readonly memory_id: string; readonly reason: string }[],
  planId = `dashboard-retract-${randomUuid()}`,
  signal?: AbortSignal,
): Promise<Result<readonly MemoryRetractionReceipt[], ApiError & { readonly recovery?: RetractionRecovery }>> {
  const result = await apiMutate<readonly MemoryRetractionReceipt[]>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/memory/retractions`,
    {
      plan_id: planId,
      retractions,
    },
    {
      signal,
      decode: (raw, status) => {
        if (status !== 200 || !isRecord(raw) || raw.ok !== true || !only(raw, ['ok', 'keeper', 'plan_id', 'retractions']) || raw.keeper !== keeper || raw.plan_id !== planId
          || !Array.isArray(raw.retractions) || raw.retractions.length !== retractions.length) {
          throw new Error('메모리 철회 결과를 확인할 수 없습니다.')
        }
        return raw.retractions.map((row, index): MemoryRetractionReceipt => {
          if (isRecord(row) && memoryId(row.memory_id) && row.memory_id === retractions[index]?.memory_id) {
            if (row.outcome === 'not_current' && only(row, ['memory_id', 'outcome'])) {
              return { memoryId: row.memory_id, outcome: 'not_current' }
            }
            if (row.outcome === 'retracted' && only(row, ['memory_id', 'outcome', ...effectFields])
              && removalCount(row, row.memory_id) !== null) {
              return { memoryId: row.memory_id, outcome: 'retracted', workingStateRetained: retainedSummary(row) }
            }
          }
          throw new Error('메모리 철회 응답에 확인 가능한 결과가 없습니다.')
        })
      },
    },
  )
  if (result.ok || retractions.length !== 1 || !retractions[0]) return result
  const recovery = readRetractionRecovery(result.error, keeper, planId, retractions[0].memory_id)
  if (!recovery) return result
  return err({ ...result.error, recovery, message: recoveryMessage(recovery), retryable: false })
}

/** What became of a correction, as far as the answer says. */
export type MemoryCorrectionAnswer =
  /** `lostSupport` counts the derived facts that left with the old text. */
  | { readonly kind: 'corrected'; readonly lostSupport: number; readonly workingStateRetained: boolean | null }
  | { readonly kind: 'already_corrected' }
  /** Nothing was written: the fact is no longer in Memory. */
  | { readonly kind: 'not_current' }
  /** Nothing was written. `invalidInput` is true only when the typed claim itself was rejected. */
  | { readonly kind: 'refused'; readonly text: string; readonly invalidInput: boolean }
  | { readonly kind: 'recovery'; readonly receipt: RetractionRecovery }
  /** It is not known whether anything was written. */
  | { readonly kind: 'unanswered' }

function correctionFailure(error: ApiError, keeper: string, correction: Correction): MemoryCorrectionAnswer {
  const row = error.body
  if (isRecord(row) && ('effect_disposition' in row || row.ok === true)) return { kind: 'unanswered' }
  switch (error.code) {
    case 'memory_fact_not_current':
      return error.status === 409 ? { kind: 'not_current' } : { kind: 'unanswered' }
    case 'memory_claim_rests_on_fact':
      if (error.status !== 409) return { kind: 'unanswered' }
      return {
        kind: 'refused',
        invalidInput: true,
        text: '이 기억을 근거로 한 다른 기억과 같은 글입니다. 저장하면 두 기억이 모두 사라지므로 다르게 적어 주세요.',
      }
    case 'memory_unwritable':
      if (error.status !== 503 || !isRecord(row) || row.ok !== false || row.code !== error.code
        || row.keeper !== keeper || row.plan_id !== correction.plan_id || row.memory_id !== correction.memory_id
        || !only(row, ['ok', 'code', 'unwritable', 'keeper', 'plan_id', 'memory_id'])
        || (row.unwritable !== 'keeper_not_registered' && row.unwritable !== 'no_writer_in_process')) return { kind: 'unanswered' }
      return {
        kind: 'refused', invalidInput: false,
        text: row.unwritable === 'keeper_not_registered'
          ? '실행 중이 아닌 Keeper의 기억은 고칠 수 없습니다. Keeper를 시작한 뒤 다시 저장하세요.'
          : '현재 이 서버에서 기억을 수정할 수 없습니다.',
      }
  }
  switch (error.kind) {
    case 'aborted':
    case 'epoch_stale':
    case 'timeout':
    case 'network':
    case 'decode':
      return { kind: 'unanswered' }
    case 'server':
      return error.status === 503 && error.code === 'snapshot_unreadable'
        ? { kind: 'refused', invalidInput: false, text: '현재 기억을 읽지 못해 수정하지 않았습니다.' }
        : { kind: 'unanswered' }
    case 'unauthorized':
    case 'forbidden':
    case 'csrf_rejected':
    case 'not_found':
    case 'conflict_cas':
      return { kind: 'refused', invalidInput: false, text: `저장하지 못했습니다: ${error.message}` }
    case 'validation':
      return {
        kind: 'refused',
        invalidInput: error.status === 400 && error.code === 'invalid_request',
        text: `저장하지 못했습니다: ${error.message}`,
      }
  }
}

/** Replaces the text of one ordinary fact. Sending the same correction again writes nothing. */
export async function postKeeperMemoryCorrection(
  keeper: string,
  submitted: Correction,
): Promise<MemoryCorrectionAnswer> {
  const epoch = currentSessionEpoch()
  const correction = { ...submitted }
  const expected = await correctedId(correction.claim)
  if (!isEpochCurrent(epoch)) return { kind: 'unanswered' }
  if (expected === null) return {
    kind: 'refused', invalidInput: false, text: '기억 ID를 확인할 수 없어 수정 요청을 보내지 않았습니다. 브라우저의 Web Crypto 지원을 확인하세요.',
  }
  const result = await apiMutate<MemoryCorrectionAnswer>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/memory/corrections`,
    correction,
    {
      timeoutMs: DEFAULT_POST_TIMEOUT_MS,
      decode: (raw, status) => {
        if (status === 200 && isRecord(raw) && raw.ok === true && raw.keeper === keeper
          && raw.plan_id === correction.plan_id && raw.memory_id === correction.memory_id
          && raw.corrected_memory_id === expected && expected !== correction.memory_id) {
          if (raw.outcome === 'already_corrected' && only(raw, correctionFields)) return { kind: 'already_corrected' }
          if (raw.outcome === 'corrected' && only(raw, [...correctionFields, ...effectFields])) {
            const lostSupport = removalCount(raw, correction.memory_id, expected)
            if (lostSupport !== null) return { kind: 'corrected', lostSupport, workingStateRetained: retainedSummary(raw) }
          }
        }
        throw new Error('기억을 고친 결과를 확인할 수 없습니다.')
      },
    },
  )
  if (result.ok) return result.value
  const receipt = readCorrectionRecovery(result.error, keeper, correction.plan_id, correction.memory_id)
  return receipt ? { kind: 'recovery', receipt } : correctionFailure(result.error, keeper, correction)
}
