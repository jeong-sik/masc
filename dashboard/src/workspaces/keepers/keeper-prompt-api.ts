/**
 * Standalone epoch-fenced API client for multi-turn Keeper prompt & context
 * history (`/prompt-captures`, `/prompt-capture`, `/prompt-diff`).
 *
 * Delegates existing `/turn-records` and `/provider-input*` reads to
 * `keepers-api.ts` so this module adds zero churn to shared keeper APIs.
 */

import { apiGet, type ApiError } from '../../core'
import type { Result } from '../../lib/result'
import {
  fetchKeeperProviderInputApi,
  fetchKeeperProviderInputPartApi,
  fetchKeeperTurnRecordsApi,
} from './keepers-api'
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
    { signal, decode: decodePromptCaptureIndex },
  )
}

export function fetchKeeperPromptCaptureApi(
  keeper: string,
  turnRef: string,
  signal?: AbortSignal,
): Promise<Result<PromptCapture, ApiError>> {
  return apiGet<PromptCapture>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/prompt-capture?turn_ref=${encodeURIComponent(turnRef)}`,
    { signal, decode: decodePromptCapture },
  )
}

export function fetchKeeperPromptDiffApi(
  keeper: string,
  fromTurnRef: string,
  toTurnRef: string,
  signal?: AbortSignal,
): Promise<Result<PromptDiff, ApiError>> {
  const qs = `from=${encodeURIComponent(fromTurnRef)}&to=${encodeURIComponent(toTurnRef)}`
  return apiGet<PromptDiff>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/prompt-diff?${qs}`,
    { signal, decode: decodePromptDiff },
  )
}
