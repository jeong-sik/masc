/**
 * Pure presentation & honesty model for `Query.reliabilityScorecard`.
 *
 * MASC Q5 Scorecard Honesty Invariants:
 * - Strictly separate `officialExternal` and `internalSmoke` (NEVER sum, blend,
 *   or average metrics across the two tiers).
 * - Render `null` / non-finite probabilities as `—` (NEVER `0%` or `0.0%`).
 * - Render `UNAVAILABLE` and missing tiers explicitly.
 */

import { SERVER_BOOTING_CODE } from '../../core/server-boot'
import type { ApiError } from '../../core/transport'
import { formatDateTimeKo } from '../../lib/format-time'
import type { ReliabilityTierData } from './pulse-reliability-scorecard-relay'

export const SCORECARD_UNAVAILABLE_MESSAGE =
  '신뢰성 점수표를 불러올 수 없거나 유효한 최신 보고서가 없습니다'

export const SCORECARD_MISSING_TIER_MESSAGE = '데이터 없음'

export const SCORECARD_NULL_RATE = '—'

/**
 * Formats a `[0.0, 1.0]` probability rate as a percentage string.
 * Returns `—` for `null`, `undefined`, or non-finite values (NEVER `0%`).
 */
export function formatScorecardRate(rate: number | null | undefined): string {
  if (rate === null || rate === undefined || !Number.isFinite(rate)) {
    return SCORECARD_NULL_RATE
  }
  return `${(rate * 100).toFixed(1)}%`
}

export function hasSafetyViolation(tier: ReliabilityTierData | null | undefined): boolean {
  return tier !== null && tier !== undefined && tier.safetyViolations > 0
}

export function formatScorecardTimestamp(generatedAt: string | null): string {
  if (!generatedAt) return SCORECARD_NULL_RATE
  return formatDateTimeKo(generatedAt, true)
}

export function formatScorecardError(error: ApiError): string {
  if (error.code === SERVER_BOOTING_CODE) {
    return '서버가 준비되는 중입니다. 잠시 후 다시 시도하세요.'
  }
  switch (error.kind) {
    case 'unauthorized':
    case 'forbidden':
      return '현재 권한으로는 신뢰성 점수표를 조회할 수 없습니다.'
    case 'timeout':
      return '신뢰성 점수표 조회 시간이 초과되었습니다. 잠시 후 다시 시도하세요.'
    case 'network':
      return '서버에 연결하지 못해 신뢰성 점수표를 불러오지 못했습니다.'
    case 'decode':
      return '신뢰성 점수표 응답을 해석하지 못했습니다.'
    default:
      return '신뢰성 점수표를 불러오지 못했습니다. 잠시 후 다시 시도하세요.'
  }
}
