/**
 * Standalone epoch-fenced API client for multi-turn Keeper prompt & context
 * history (`/prompt-captures`, `/prompt-capture`, `/prompt-diff`).
 *
 * Delegates existing `/turn-records` and `/provider-input*` reads to
 * `keeper-turn-evidence-api.ts`.
 */

import { apiGet, type ApiError } from '../../core'
import { apiReadOnce } from '../../core/transport'
import type { Result } from '../../lib/result'
import {
  fetchKeeperProviderInputApi,
  fetchKeeperProviderInputPartApi,
  fetchKeeperTurnRecordsApi,
} from './keeper-turn-evidence-api'
import {
  decodePromptCapture,
  decodePromptCaptureIndex,
  decodePromptDiff,
  type PromptCapture,
  type PromptCaptureIndexPage,
  type PromptDiff,
} from './prompt-capture-wire'

export {
  fetchKeeperProviderInputApi,
  fetchKeeperProviderInputPartApi,
  fetchKeeperTurnRecordsApi,
}

export function fetchKeeperPromptCapturesApi(
  keeper: string,
  limit = 60,
  signal?: AbortSignal,
): Promise<Result<PromptCaptureIndexPage, ApiError>> {
  return apiGet<PromptCaptureIndexPage>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/prompt-captures?limit=${limit}`,
    { signal, decode: raw => {
      const page = decodePromptCaptureIndex(raw)
      if (page.keeper !== keeper) throw new Error('요청한 Keeper와 턴 목록의 소유자가 다릅니다.')
      return page
    } },
  )
}

export function fetchKeeperPromptCaptureApi(
  keeper: string,
  turnRef: string,
  signal?: AbortSignal,
): Promise<Result<PromptCapture, ApiError>> {
  // Distinct preparations have separate resource keys but the same URL.
  // A replacement must not join a request sent before the retry.
  const path = `/api/v1/keepers/${encodeURIComponent(keeper)}/prompt-capture?turn_ref=${encodeURIComponent(turnRef)}`
  return apiReadOnce<PromptCapture>(
    { method: 'GET', path, cache: 'no-store' },
    { signal, decode: raw => {
      const capture = decodePromptCapture(raw)
      if (capture.keeper !== keeper || capture.turn_ref !== turnRef) throw new Error('요청한 턴과 입력 기록이 다릅니다.')
      return capture
    } },
  )
}

export function fetchKeeperPromptDiffApi(
  keeper: string,
  fromTurnRef: string,
  toTurnRef: string,
  signal?: AbortSignal,
): Promise<Result<PromptDiff, ApiError>> {
  const qs = `from=${encodeURIComponent(fromTurnRef)}&to=${encodeURIComponent(toTurnRef)}`
  return apiReadOnce<PromptDiff>(
    { method: 'GET', path: `/api/v1/keepers/${encodeURIComponent(keeper)}/prompt-diff?${qs}`, cache: 'no-store' },
    { signal, decode: raw => {
      const diff = decodePromptDiff(raw)
      if (diff.keeper !== keeper || diff.from_turn_ref !== fromTurnRef || diff.to_turn_ref !== toTurnRef) {
        throw new Error('요청한 Keeper와 비교할 턴이 일치하지 않습니다.')
      }
      return diff
    } },
  )
}
