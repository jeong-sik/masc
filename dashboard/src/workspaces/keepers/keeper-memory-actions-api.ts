/** What a person does to a Keeper's memory: acts on facts and retractions. */

import { err, type Result } from '../../lib/result'
import { readRetractionRecovery, recoveryMessage, type RetractionRecovery } from './keeper-retraction-recovery'
import { type ApiError, apiMutate } from '../../core/transport'
import { randomUuid } from '../../lib/uuid'
import type { MemoryActPayload } from './types'
import { isRecord } from '../../lib/type-guards'

export function postKeeperMemoryAct(keeper: string, payload: MemoryActPayload, signal?: AbortSignal) {
  return apiMutate<Record<string, unknown>>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/memory/act`,
    payload,
    {
      signal,
      decode: (raw) => {
        if (!isRecord(raw) || raw.ok !== true || raw.keeper !== keeper || raw.action !== payload.action) {
          throw new Error('메모리 복구 결과를 확인할 수 없습니다.')
        }
        return raw
      },
    },
  )
}

type MemoryRetractionReceipt = {
  readonly memoryId: string
  readonly outcome: 'retracted' | 'not_current'
}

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
          return { memoryId: row.memory_id, outcome: row.outcome }
        })
      },
    },
  )
  if (result.ok || retractions.length !== 1 || !retractions[0]) return result
  const recovery = readRetractionRecovery(result.error, keeper, planId, retractions[0].memory_id)
  if (!recovery) return result
  return err({ ...result.error, recovery, message: recoveryMessage(recovery), retryable: false })
}
