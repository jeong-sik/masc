/** What a person does to the facts a Keeper remembers: retractions and corrections. */

import { err, type Result } from '../../lib/result'
import {
  readCorrectionRecovery, readRetractionRecovery, recoveryMessage, type RetractionRecovery,
} from './keeper-retraction-recovery'
import { type ApiError, apiMutate } from '../../core/transport'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { randomUuid } from '../../lib/uuid'
import { isRecord } from '../../lib/type-guards'

// A confirmed edit stays confirmed if an older server has no observation.
// Only the writer can say a summary was retained in that same commit.
function retainedSummary(row: Record<string, unknown>): boolean | null {
  return typeof row.working_state_retained === 'boolean' ? row.working_state_retained : null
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
      decode: (raw) => {
        if (!isRecord(raw) || raw.ok !== true || raw.keeper !== keeper || raw.plan_id !== planId
          || !Array.isArray(raw.retractions) || raw.retractions.length !== retractions.length) {
          throw new Error('메모리 철회 결과를 확인할 수 없습니다.')
        }
        return raw.retractions.map((row, index): MemoryRetractionReceipt => {
          if (!isRecord(row) || typeof row.memory_id !== 'string' || row.memory_id !== retractions[index]?.memory_id
            || (row.outcome !== 'retracted' && row.outcome !== 'not_current')) {
            throw new Error('메모리 철회 응답에 확인 가능한 결과가 없습니다.')
          }
          return row.outcome === 'retracted'
            ? { memoryId: row.memory_id, outcome: row.outcome, workingStateRetained: retainedSummary(row) }
            : { memoryId: row.memory_id, outcome: row.outcome }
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

function correctionFailure(error: ApiError): MemoryCorrectionAnswer {
  switch (error.code) {
    case 'memory_fact_not_current':
      return { kind: 'not_current' }
    case 'memory_claim_rests_on_fact':
      return {
        kind: 'refused',
        invalidInput: true,
        text: '이 기억을 근거로 한 다른 기억과 같은 글입니다. 저장하면 두 기억이 모두 사라지므로 다르게 적어 주세요.',
      }
    case 'memory_unwritable':
      // A receipt that names an effect reached the writer. This one could not be
      // read, so what became of the write is not known.
      if (!isRecord(error.body) || 'effect_disposition' in error.body) return { kind: 'unanswered' }
      return {
        kind: 'refused',
        invalidInput: false,
        text: error.body.unwritable === 'keeper_not_registered'
          ? '실행 중이 아닌 Keeper의 기억은 고칠 수 없습니다. Keeper를 시작한 뒤 다시 저장하세요.'
          : `지금은 이 Keeper의 기억을 저장할 수 없습니다. (${String(error.body.unwritable)})`,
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
      // The route names each of its refusals. A 5xx without a code is a handler
      // that raised or a proxy in between, and the write may have been made.
      return error.code === null
        ? { kind: 'unanswered' }
        : { kind: 'refused', invalidInput: false, text: `저장하지 못했습니다: ${error.message}` }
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
  correction: { readonly plan_id: string; readonly memory_id: string; readonly claim: string },
): Promise<MemoryCorrectionAnswer> {
  const result = await apiMutate<MemoryCorrectionAnswer>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/memory/corrections`,
    correction,
    {
      timeoutMs: DEFAULT_POST_TIMEOUT_MS,
      decode: (raw) => {
        if (isRecord(raw) && raw.ok === true && raw.keeper === keeper
          && raw.plan_id === correction.plan_id && raw.memory_id === correction.memory_id) {
          if (raw.outcome === 'already_corrected') return { kind: 'already_corrected' }
          if (raw.outcome === 'corrected' && Array.isArray(raw.support_invalidations)) {
            return { kind: 'corrected', lostSupport: raw.support_invalidations.length, workingStateRetained: retainedSummary(raw) }
          }
        }
        throw new Error('기억을 고친 결과를 확인할 수 없습니다.')
      },
    },
  )
  if (result.ok) return result.value
  const receipt = readCorrectionRecovery(result.error, keeper, correction.plan_id, correction.memory_id)
  return receipt ? { kind: 'recovery', receipt } : correctionFailure(result.error)
}
