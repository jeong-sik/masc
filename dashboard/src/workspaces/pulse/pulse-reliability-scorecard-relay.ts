/**
 * Relay GraphQL reader for `Query.reliabilityScorecard`.
 *
 * Uses `fetchRelaySnapshot(..., { noStore: true })` so session or account
 * changes never serve stale benchmark reports from shared caches.
 */

import { graphql } from 'relay-runtime'
import type {
  PulseReliabilityScorecardQuery,
  ReliabilityScorecardStatus as RelayReliabilityScorecardStatus,
} from '../../__generated__/PulseReliabilityScorecardQuery.graphql'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import { decodeFailed, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'

export type ReliabilityScorecardStatus = 'AVAILABLE' | 'UNAVAILABLE'

export interface ReliabilityCohortData {
  readonly suiteId: string
  readonly harness: string
  readonly arm: string
  readonly profileKind: string
  readonly settingsId: string
  readonly datasetRevisions: readonly string[]
  readonly k: number
  readonly passAt1: number | null
  readonly passAtK: number | null
  readonly passHatK: number | null
  readonly episodes: number
  readonly scoredEpisodes: number
  readonly unscoredEpisodes: number
  readonly passed: number
  readonly runPassRate: number | null
}

export interface ReliabilityTierData {
  readonly suitesCount: number
  readonly safetyMeasured: number
  readonly safetyViolations: number
  readonly cohorts: readonly ReliabilityCohortData[]
  readonly episodes: number
  readonly scoredEpisodes: number
  readonly unscoredEpisodes: number
  readonly passed: number
  readonly runPassRate: number | null
}

export interface ReliabilityScorecardData {
  readonly status: ReliabilityScorecardStatus
  readonly campaignId: string | null
  readonly generatedAt: string | null
  readonly officialExternal: ReliabilityTierData | null
  readonly internalSmoke: ReliabilityTierData | null
}

const pulseReliabilityScorecardQuery = graphql`
  query PulseReliabilityScorecardQuery {
    reliabilityScorecard {
      status
      campaignId
      generatedAt
      officialExternal {
        suitesCount
        safetyMeasured
        safetyViolations
        episodes
        scoredEpisodes
        unscoredEpisodes
        passed
        runPassRate
        cohorts {
          suiteId
          harness
          arm
          profileKind
          settingsId
          datasetRevisions
          k
          passAt1
          passAtK
          passHatK
          episodes
          scoredEpisodes
          unscoredEpisodes
          passed
          runPassRate
        }
      }
      internalSmoke {
        suitesCount
        safetyMeasured
        safetyViolations
        episodes
        scoredEpisodes
        unscoredEpisodes
        passed
        runPassRate
        cohorts {
          suiteId
          harness
          arm
          profileKind
          settingsId
          datasetRevisions
          k
          passAt1
          passAtK
          passHatK
          episodes
          scoredEpisodes
          unscoredEpisodes
          passed
          runPassRate
        }
      }
    }
  }
`

function finiteRateOrNull(value: number | null | undefined): number | null {
  return typeof value === 'number' && Number.isFinite(value) ? value : null
}

function nonNegInt(value: number, field: string): number {
  if (!Number.isInteger(value) || value < 0) {
    throw new Error(`${field} must be a non-negative integer`)
  }
  return value
}

function decodeStatus(raw: RelayReliabilityScorecardStatus): ReliabilityScorecardStatus {
  return raw === 'AVAILABLE' ? 'AVAILABLE' : 'UNAVAILABLE'
}

type RawTier = NonNullable<PulseReliabilityScorecardQuery['response']['reliabilityScorecard']['officialExternal']>

function decodeTier(raw: RawTier | null | undefined, label: string): ReliabilityTierData | null {
  if (raw == null) return null
  return {
    suitesCount: nonNegInt(raw.suitesCount, `${label}.suitesCount`),
    safetyMeasured: nonNegInt(raw.safetyMeasured, `${label}.safetyMeasured`),
    safetyViolations: nonNegInt(raw.safetyViolations, `${label}.safetyViolations`),
    episodes: nonNegInt(raw.episodes, `${label}.episodes`),
    scoredEpisodes: nonNegInt(raw.scoredEpisodes, `${label}.scoredEpisodes`),
    unscoredEpisodes: nonNegInt(raw.unscoredEpisodes, `${label}.unscoredEpisodes`),
    passed: nonNegInt(raw.passed, `${label}.passed`),
    runPassRate: finiteRateOrNull(raw.runPassRate),
    cohorts: raw.cohorts.map((cohort, idx) => ({
      suiteId: cohort.suiteId,
      harness: cohort.harness,
      arm: cohort.arm,
      profileKind: cohort.profileKind,
      settingsId: cohort.settingsId,
      datasetRevisions: [...cohort.datasetRevisions],
      k: nonNegInt(cohort.k, `${label}.cohorts[${idx}].k`),
      passAt1: finiteRateOrNull(cohort.passAt1),
      passAtK: finiteRateOrNull(cohort.passAtK),
      passHatK: finiteRateOrNull(cohort.passHatK),
      episodes: nonNegInt(cohort.episodes, `${label}.cohorts[${idx}].episodes`),
      scoredEpisodes: nonNegInt(cohort.scoredEpisodes, `${label}.cohorts[${idx}].scoredEpisodes`),
      unscoredEpisodes: nonNegInt(cohort.unscoredEpisodes, `${label}.cohorts[${idx}].unscoredEpisodes`),
      passed: nonNegInt(cohort.passed, `${label}.cohorts[${idx}].passed`),
      runPassRate: finiteRateOrNull(cohort.runPassRate),
    })),
  }
}

export function decodeReliabilityScorecard(
  response: PulseReliabilityScorecardQuery['response'],
): Result<ReliabilityScorecardData, ApiError> {
  const raw = response.reliabilityScorecard
  if (raw == null) {
    return err(decodeFailed('신뢰성 점수표 응답이 비어 있습니다.', 'reliability_scorecard_decode_error'))
  }
  try {
    const status = decodeStatus(raw.status)
    return ok({
      status,
      campaignId: raw.campaignId?.trim() || null,
      generatedAt: raw.generatedAt?.trim() || null,
      officialExternal: decodeTier(raw.officialExternal, 'officialExternal'),
      internalSmoke: decodeTier(raw.internalSmoke, 'internalSmoke'),
    })
  } catch {
    return err(decodeFailed('신뢰성 점수표 응답 형식이 올바르지 않습니다.', 'reliability_scorecard_decode_error'))
  }
}

export async function fetchReliabilityScorecardRelay(
  signal?: AbortSignal,
): Promise<Result<ReliabilityScorecardData, ApiError>> {
  const res = await fetchRelaySnapshot<PulseReliabilityScorecardQuery>(
    pulseReliabilityScorecardQuery,
    {},
    { signal, noStore: true, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
  )
  if (!res.ok) return res
  return decodeReliabilityScorecard(res.value)
}
