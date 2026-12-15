/**
 * Shared Relay GraphQL readers for `Query.candleLedger` and `Query.goalCandle`.
 *
 * - Every milli-Candle monetary value travels as a decimal `String!` in GraphQL
 *   so 63-bit OCaml ints and arbitrary-precision `Z.t` totals never overflow
 *   32-bit GraphQL `Int`. Exact decimal strings are validated and preserved for
 *   lossless display/wallet consumers.
 * - Every GraphQL union (`CandleLedgerResult`, `GoalCandleResult`) and enum
 *   handles `%other` / `%future added value` exhaustively and fails closed.
 * - `Query.candleLedger` requires `CanReadState`; `Query.goalCandle` requires
 *   `CanAdmin`. Both surface `GoalCandleWorkspaceMismatch` (409) /
 *   `GoalCandleInvalidWorkspace` (400) / `CandleLedgerUnavailable` (503) as
 *   structured `ApiError` values.
 */

import { graphql } from 'relay-runtime'
import type {
  CandleConfigurationState,
  CandleDiagnosticKind,
  CandleEventKind,
  CandleHalfLifeMode,
  CandleLedgerState,
  CandlePricingMode,
  CandleTabLedgerQuery,
  CandleUnattributedReason,
} from '../__generated__/CandleTabLedgerQuery.graphql'
import type {
  GoalCandleExecutionState,
  GoalCandleHoldOrigin,
  GoalCandleLedgerState,
  GoalCandleObservationQuery,
  GoalCandlePayoutState,
  GoalCandleUnavailableReason,
} from '../__generated__/GoalCandleObservationQuery.graphql'
import type { KeeperCandleLedgerQuery } from '../__generated__/KeeperCandleLedgerQuery.graphql'
import type { PulseCandleLedgerQuery } from '../__generated__/PulseCandleLedgerQuery.graphql'
import { fetchRelaySnapshot } from '../core/relay-environment'
import { formatObserved } from '../core/resource-cache'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import type {
  CandleBalanceRow as KeeperCandleBalanceRow,
  CandleLedgerEventRow,
  KeeperCandleLedgerData,
} from '../workspaces/keepers/types'
import type { PulseCandleDigest } from '../workspaces/pulse/types'
import {
  asNonEmptyString,
  isRecord,
  parseCandleMilli,
  type CandleBalanceRow as WorkCandleBalanceRow,
  type CandleDiagnosticItem,
  type CandleEventRow,
  type CandleLedgerData,
} from '../workspaces/work/types'
import { formatMilliCandleObserved } from './keeper-diagnostics'

const candleTabLedgerQuery = graphql`
  query CandleTabLedgerQuery($limit: Int) {
    candleLedger(limit: $limit) {
      __typename
      ... on CandleLedgerReady {
        ledgerState
        totalEvents
        balanceError
        policy {
          configuration
          disabledReason
          pricingMode
          halfLife {
            mode
            halfLifeHours
            halfLifeSec
          }
        }
        supply {
          issuedMilli
          burnedMilli
          circulatingMilli
          totalSupplyMilli
          activeKeepers
        }
        balances {
          keeper
          balanceMilli
          decayedMilli
          lastEventUnix
          ownedItems
          equipped {
            face
            neck
            head
            hand
            base
            back
          }
        }
        diagnostics {
          unattributedCount
          backlogFencedCount
          zeroLinkedTasksGoals
          heldWindowsCount
          items {
            goalId
            title
            kind
            reason
            observation
            linkedTaskCount
            candidateTaskCount
            candidateKeeperCount
            atUnix
            diagnosticHint
          }
        }
        recentEvents {
          seq
          atUnix
          atRfc3339
          kind
          totalMilli
          amountMilli
          allocations {
            amountMilli
          }
        }
      }
      ... on CandleLedgerUnavailable {
        reason
      }
    }
  }
`

const goalCandleObservationQuery = graphql`
  query GoalCandleObservationQuery(
    $goalId: String!
    $expectedBasePath: String!
    $expectedMascRoot: String!
  ) {
    goalCandle(
      goalId: $goalId
      expectedBasePath: $expectedBasePath
      expectedMascRoot: $expectedMascRoot
    ) {
      __typename
      ... on GoalCandleObserved {
        goalId
        configuration
        executionState
        executionReason
        observationJson
        ledger {
          state
          unavailableReason
          payout {
            state
            origin
            requestId
            verificationRunId
          }
        }
      }
      ... on GoalCandleWorkspaceMismatch {
        message
      }
      ... on GoalCandleInvalidWorkspace {
        message
      }
    }
  }
`

const pulseCandleLedgerQuery = graphql`
  query PulseCandleLedgerQuery($limit: Int) {
    candleLedger(limit: $limit) {
      __typename
      ... on CandleLedgerReady {
        ledgerState
        totalEvents
        policy {
          configuration
          disabledReason
          pricingMode
          halfLife {
            mode
            halfLifeHours
          }
        }
        supply {
          issuedMilli
          burnedMilli
          circulatingMilli
          activeKeepers
        }
      }
      ... on CandleLedgerUnavailable {
        reason
      }
    }
  }
`

const keeperCandleLedgerQuery = graphql`
  query KeeperCandleLedgerQuery($keeper: String, $limit: Int) {
    candleLedger(keeper: $keeper, limit: $limit) {
      __typename
      ... on CandleLedgerReady {
        ledgerState
        totalEvents
        balanceError
        policy {
          configuration
          disabledReason
          pricingMode
          halfLife {
            mode
            halfLifeHours
          }
        }
        supply {
          issuedMilli
          burnedMilli
          circulatingMilli
        }
        balances {
          keeper
          balanceMilli
          decayedMilli
          lastEventUnix
          ownedItems
        }
        recentEvents {
          seq
          atUnix
          atRfc3339
          kind
          item
          slot
          choice
          equipped
          goalId
          amountMilli
          reason
        }
      }
      ... on CandleLedgerUnavailable {
        reason
      }
    }
  }
`

function decodeError(code: string, message: string): ApiError {
  return {
    kind: 'decode',
    status: 200,
    code,
    message,
    retryable: false,
  }
}

function ledgerUnavailableError(reason: string): ApiError {
  return {
    kind: 'server',
    status: 503,
    code: 'candle_ledger_unavailable',
    message: reason.trim() || 'Candle 원장을 읽을 수 없습니다.',
    retryable: true,
  }
}

function validateDecimalMilliString(raw: string): string | null {
  const trimmed = raw.trim()
  if (!trimmed || !/^-?\d+(?:\.\d+)?$/.test(trimmed)) return null
  return trimmed
}

function exactUnsignedLedgerMilli(raw: string | null | undefined): string | null {
  if (typeof raw !== 'string') return null
  const trimmed = raw.trim()
  return /^\d+$/.test(trimmed) ? trimmed : null
}

function mapLedgerState(state: CandleLedgerState): 'missing' | 'present' | null {
  switch (state) {
    case 'MISSING':
      return 'missing'
    case 'PRESENT':
      return 'present'
    default: {
      const unknown: '%future added value' = state
      void unknown
      return null
    }
  }
}

function mapConfigurationState(
  state: CandleConfigurationState,
): 'off' | 'disabled' | 'enabled' | null {
  switch (state) {
    case 'OFF':
      return 'off'
    case 'DISABLED':
      return 'disabled'
    case 'ENABLED':
      return 'enabled'
    default: {
      const unknown: '%future added value' = state
      void unknown
      return null
    }
  }
}

function mapPricingMode(
  mode: CandlePricingMode,
): 'off' | 'disabled' | 'fixed' | 'supply_scaled' | null {
  switch (mode) {
    case 'OFF':
      return 'off'
    case 'DISABLED':
      return 'disabled'
    case 'FIXED':
      return 'fixed'
    case 'SUPPLY_SCALED':
      return 'supply_scaled'
    default: {
      const unknown: '%future added value' = mode
      void unknown
      return null
    }
  }
}

function mapHalfLifeMode(mode: CandleHalfLifeMode): 'off' | 'decay' | null {
  switch (mode) {
    case 'OFF':
      return 'off'
    case 'DECAY':
      return 'decay'
    default: {
      const unknown: '%future added value' = mode
      void unknown
      return null
    }
  }
}

function mapDiagnosticKind(
  kind: CandleDiagnosticKind,
): 'candidate_window_held' | 'unattributed' | null {
  switch (kind) {
    case 'CANDIDATE_WINDOW_HELD':
      return 'candidate_window_held'
    case 'UNATTRIBUTED':
      return 'unattributed'
    default: {
      const unknown: '%future added value' = kind
      void unknown
      return null
    }
  }
}

function mapUnattributedReason(
  reason: CandleUnattributedReason,
): 'no_candidates' | 'all_unrelated' | 'no_related_keepers' | 'window_released' | null {
  switch (reason) {
    case 'NO_CANDIDATES':
      return 'no_candidates'
    case 'ALL_UNRELATED':
      return 'all_unrelated'
    case 'NO_RELATED_KEEPERS':
      return 'no_related_keepers'
    case 'WINDOW_RELEASED':
      return 'window_released'
    default: {
      const unknown: '%future added value' = reason
      void unknown
      return null
    }
  }
}

function mapEventKind(kind: CandleEventKind): string | null {
  switch (kind) {
    case 'HALF_LIFE_SET':
      return 'half_life_set'
    case 'SNAPSHOT':
      return 'snapshot'
    case 'PAYOUT_OWED':
      return 'payout_owed'
    case 'CANDIDATES':
      return 'candidates'
    case 'CANDIDATES_FENCED':
      return 'candidates_fenced'
    case 'CANDIDATE_WINDOW_HELD':
      return 'candidate_window_held'
    case 'CANDIDATE_WINDOW_RELEASED':
      return 'candidate_window_released'
    case 'PAID':
      return 'paid'
    case 'UNATTRIBUTED':
      return 'unattributed'
    case 'PAYOUT_FAILED':
      return 'payout_failed'
    case 'PURCHASED':
      return 'purchased'
    case 'GRANTED':
      return 'granted'
    case 'GIFTED':
      return 'gifted'
    case 'GIFTED_ITEM':
      return 'gifted_item'
    case 'EQUIPPED':
      return 'equipped'
    default: {
      const unknown: '%future added value' = kind
      void unknown
      return null
    }
  }
}

function mapGoalExecutionState(state: GoalCandleExecutionState): 'not_observed' | null {
  switch (state) {
    case 'NOT_OBSERVED':
      return 'not_observed'
    default: {
      const unknown: '%future added value' = state
      void unknown
      return null
    }
  }
}

function mapGoalLedgerState(
  state: GoalCandleLedgerState,
): 'missing' | 'unavailable' | 'observed' | null {
  switch (state) {
    case 'MISSING':
      return 'missing'
    case 'UNAVAILABLE':
      return 'unavailable'
    case 'OBSERVED':
      return 'observed'
    default: {
      const unknown: '%future added value' = state
      void unknown
      return null
    }
  }
}

function mapGoalUnavailableReason(
  reason: GoalCandleUnavailableReason,
): 'locked' | 'unreadable' | 'invalid_row' | null {
  switch (reason) {
    case 'LOCKED':
      return 'locked'
    case 'UNREADABLE':
      return 'unreadable'
    case 'INVALID_ROW':
      return 'invalid_row'
    default: {
      const unknown: '%future added value' = reason
      void unknown
      return null
    }
  }
}

function mapGoalPayoutState(
  state: GoalCandlePayoutState,
):
  | 'no_recorded_obligation'
  | 'owed'
  | 'held'
  | 'paid'
  | 'unattributed'
  | 'payout_failed'
  | 'inconsistent'
  | null {
  switch (state) {
    case 'NO_RECORDED_OBLIGATION':
      return 'no_recorded_obligation'
    case 'OWED':
      return 'owed'
    case 'HELD':
      return 'held'
    case 'PAID':
      return 'paid'
    case 'UNATTRIBUTED':
      return 'unattributed'
    case 'PAYOUT_FAILED':
      return 'payout_failed'
    case 'INCONSISTENT':
      return 'inconsistent'
    default: {
      const unknown: '%future added value' = state
      void unknown
      return null
    }
  }
}

function mapGoalHoldOrigin(
  origin: GoalCandleHoldOrigin,
): 'stored' | 'derived_candidates' | null {
  switch (origin) {
    case 'STORED':
      return 'stored'
    case 'DERIVED_CANDIDATES':
      return 'derived_candidates'
    default: {
      const unknown: '%future added value' = origin
      void unknown
      return null
    }
  }
}

export function mapRelayCandleTabLedger(
  result: CandleTabLedgerQuery['response']['candleLedger'],
): Result<CandleLedgerData, ApiError> {
  switch (result.__typename) {
    case 'CandleLedgerUnavailable':
      return err(ledgerUnavailableError(result.reason))
    case 'CandleLedgerReady': {
      const ledgerState = mapLedgerState(result.ledgerState)
      if (!ledgerState) {
        return err(decodeError('candle_decode_error', `알 수 없는 ledgerState: ${String(result.ledgerState)}`))
      }
      const configuration = mapConfigurationState(result.policy.configuration)
      if (!configuration) {
        return err(decodeError('candle_decode_error', `알 수 없는 policy.configuration: ${String(result.policy.configuration)}`))
      }
      const pricingMode = mapPricingMode(result.policy.pricingMode)
      if (!pricingMode) {
        return err(decodeError('candle_decode_error', `알 수 없는 policy.pricingMode: ${String(result.policy.pricingMode)}`))
      }
      const halfLifeMode = mapHalfLifeMode(result.policy.halfLife.mode)
      if (!halfLifeMode) {
        return err(decodeError('candle_decode_error', `알 수 없는 policy.halfLife.mode: ${String(result.policy.halfLife.mode)}`))
      }

      const issuedMilliRaw = validateDecimalMilliString(result.supply.issuedMilli)
      const burnedMilliRaw = validateDecimalMilliString(result.supply.burnedMilli)
      const circulatingMilliRaw = validateDecimalMilliString(result.supply.circulatingMilli)
      const totalSupplyMilliRaw = validateDecimalMilliString(result.supply.totalSupplyMilli)
      if (!issuedMilliRaw || !burnedMilliRaw || !circulatingMilliRaw || !totalSupplyMilliRaw) {
        return err(decodeError('candle_decode_error', 'Candle supply milli 값이 올바른 10진 문자열이 아닙니다.'))
      }

      const balances: WorkCandleBalanceRow[] = []
      for (const row of result.balances) {
        const keeper = asNonEmptyString(row.keeper)
        if (!keeper) continue
        const balanceMilliRaw = validateDecimalMilliString(row.balanceMilli)
        const decayedMilliRaw = validateDecimalMilliString(row.decayedMilli)
        if (!balanceMilliRaw || !decayedMilliRaw) {
          return err(decodeError('candle_decode_error', `Keeper ${keeper}의 Candle 잔액 형식이 잘못되었습니다.`))
        }
        balances.push({
          keeper,
          balanceMilli: parseCandleMilli(balanceMilliRaw) ?? 0,
          balanceMilliRaw,
          decayedMilli: parseCandleMilli(decayedMilliRaw),
          decayedMilliRaw,
          lastEventUnix: row.lastEventUnix ?? null,
          ownedItems: [...row.ownedItems],
          equipped: {
            face: asNonEmptyString(row.equipped.face),
            neck: asNonEmptyString(row.equipped.neck),
            head: asNonEmptyString(row.equipped.head),
            hand: asNonEmptyString(row.equipped.hand),
            base: asNonEmptyString(row.equipped.base),
            back: asNonEmptyString(row.equipped.back),
          },
        })
      }

      const diagItems: CandleDiagnosticItem[] = []
      for (const item of result.diagnostics.items) {
        const goalId = asNonEmptyString(item.goalId)
        if (!goalId) continue
        const kind = mapDiagnosticKind(item.kind)
        if (!kind) {
          return err(decodeError('candle_decode_error', `알 수 없는 diagnostic kind: ${String(item.kind)}`))
        }
        let reason: string | null = null
        if (item.reason !== null && item.reason !== undefined) {
          reason = mapUnattributedReason(item.reason)
          if (!reason) {
            return err(decodeError('candle_decode_error', `알 수 없는 diagnostic reason: ${String(item.reason)}`))
          }
        }
        diagItems.push({
          goalId,
          title: asNonEmptyString(item.title),
          kind,
          reason,
          observation: item.observation,
          linkedTaskCount: item.linkedTaskCount,
          candidateTaskCount: item.candidateTaskCount ?? null,
          candidateKeeperCount: item.candidateKeeperCount ?? null,
          atUnix: item.atUnix,
          diagnosticHint: item.diagnosticHint,
        })
      }

      const recentEvents: CandleEventRow[] = []
      for (const ev of result.recentEvents) {
        const kind = mapEventKind(ev.kind)
        if (!kind) {
          return err(decodeError('candle_decode_error', `알 수 없는 Candle event kind: ${String(ev.kind)}`))
        }
        recentEvents.push({
          seq: ev.seq,
          atUnix: ev.atUnix,
          atRfc3339: ev.atRfc3339,
          kind,
          raw: {
            total_milli: ev.totalMilli ?? undefined,
            amount_milli: ev.amountMilli ?? undefined,
            allocations: ev.allocations.map((a) => ({ amount_milli: a.amountMilli })),
          },
        })
      }

      return ok({
        ledgerState,
        totalEvents: result.totalEvents,
        balanceError: asNonEmptyString(result.balanceError),
        policy: {
          configuration,
          disabledReason: asNonEmptyString(result.policy.disabledReason),
          pricingMode,
          halfLifeMode,
          halfLifeHours: result.policy.halfLife.halfLifeHours ?? null,
          halfLifeSec: result.policy.halfLife.halfLifeSec ?? null,
        },
        supply: {
          issuedMilli: parseCandleMilli(issuedMilliRaw),
          issuedMilliRaw,
          burnedMilli: parseCandleMilli(burnedMilliRaw),
          burnedMilliRaw,
          circulatingMilli: parseCandleMilli(circulatingMilliRaw),
          circulatingMilliRaw,
          totalSupplyMilli: parseCandleMilli(totalSupplyMilliRaw),
          totalSupplyMilliRaw,
          activeKeepers: result.supply.activeKeepers,
        },
        balances,
        diagnostics: {
          unattributedCount: result.diagnostics.unattributedCount,
          backlogFencedCount: result.diagnostics.backlogFencedCount,
          zeroLinkedTasksGoals: result.diagnostics.zeroLinkedTasksGoals,
          heldWindowsCount: result.diagnostics.heldWindowsCount,
          items: diagItems,
        },
        recentEvents,
      })
    }
    default: {
      const unknown: '%other' = result.__typename
      return err(decodeError('candle_decode_error', `알 수 없는 CandleLedgerResult: ${String(unknown)}`))
    }
  }
}

export async function fetchCandleTabLedger(
  limit = 100,
  signal?: AbortSignal,
): Promise<Result<CandleLedgerData, ApiError>> {
  const res = await fetchRelaySnapshot<CandleTabLedgerQuery>(
    candleTabLedgerQuery,
    { limit },
    { signal },
  )
  if (!res.ok) return res
  return mapRelayCandleTabLedger(res.value.candleLedger)
}

export interface GoalCandleHeldIdentity {
  readonly requestId: string
  readonly verificationRunId: string
}

export interface GoalCandleObservationPayload {
  readonly goalId: string
  readonly configuration: 'off' | 'disabled' | 'enabled'
  readonly ledgerState: 'missing' | 'unavailable' | 'observed'
  readonly held: GoalCandleHeldIdentity | null
  readonly data: Record<string, unknown>
}

export function mapRelayGoalCandleObservation(
  result: GoalCandleObservationQuery['response']['goalCandle'],
  expectedGoalId: string,
): Result<GoalCandleObservationPayload, ApiError> {
  switch (result.__typename) {
    case 'GoalCandleWorkspaceMismatch':
      return err({
        kind: 'conflict_cas',
        status: 409,
        code: 'workspace_precondition_failed',
        message: result.message.trim() || '워크스페이스 사전 조건이 일치하지 않습니다.',
        retryable: false,
      })
    case 'GoalCandleInvalidWorkspace':
      return err({
        kind: 'validation',
        status: 400,
        code: 'invalid_workspace_precondition',
        message: result.message.trim() || '워크스페이스 사전 조건 형식이 올바르지 않습니다.',
        retryable: false,
      })
    case 'GoalCandleObserved': {
      if (result.goalId !== expectedGoalId) {
        return err(
          decodeError(
            'goal_candle_mismatch',
            '요청한 Goal의 Candle 지급 상태를 확인할 수 없습니다.',
          ),
        )
      }
      const configuration = mapConfigurationState(result.configuration)
      if (!configuration) {
        return err(
          decodeError(
            'goal_candle_decode_error',
            `알 수 없는 GoalCandle configuration: ${String(result.configuration)}`,
          ),
        )
      }
      const executionState = mapGoalExecutionState(result.executionState)
      if (!executionState) {
        return err(
          decodeError(
            'goal_candle_decode_error',
            `알 수 없는 GoalCandle executionState: ${String(result.executionState)}`,
          ),
        )
      }
      const ledgerState = mapGoalLedgerState(result.ledger.state)
      if (!ledgerState) {
        return err(
          decodeError(
            'goal_candle_decode_error',
            `알 수 없는 GoalCandle ledger.state: ${String(result.ledger.state)}`,
          ),
        )
      }
      if (result.ledger.unavailableReason !== null && result.ledger.unavailableReason !== undefined) {
        const mappedReason = mapGoalUnavailableReason(result.ledger.unavailableReason)
        if (!mappedReason) {
          return err(
            decodeError(
              'goal_candle_decode_error',
              `알 수 없는 GoalCandle unavailableReason: ${String(result.ledger.unavailableReason)}`,
            ),
          )
        }
      }
      let held: GoalCandleHeldIdentity | null = null
      if (result.ledger.payout !== null && result.ledger.payout !== undefined) {
        const payoutState = mapGoalPayoutState(result.ledger.payout.state)
        if (!payoutState) {
          return err(
            decodeError(
              'goal_candle_decode_error',
              `알 수 없는 GoalCandle payout.state: ${String(result.ledger.payout.state)}`,
            ),
          )
        }
        let origin: 'stored' | 'derived_candidates' | null = null
        if (result.ledger.payout.origin !== null && result.ledger.payout.origin !== undefined) {
          origin = mapGoalHoldOrigin(result.ledger.payout.origin)
          if (!origin) {
            return err(
              decodeError(
                'goal_candle_decode_error',
                `알 수 없는 GoalCandle payout.origin: ${String(result.ledger.payout.origin)}`,
              ),
            )
          }
        }
        if (ledgerState === 'observed' && payoutState === 'held' && origin === 'stored') {
          const requestId = asNonEmptyString(result.ledger.payout.requestId)
          const verificationRunId = asNonEmptyString(result.ledger.payout.verificationRunId)
          if (requestId && verificationRunId) {
            held = { requestId, verificationRunId }
          }
        }
      }

      let parsedData: unknown
      try {
        parsedData = JSON.parse(result.observationJson) as unknown
      } catch {
        return err(
          decodeError(
            'goal_candle_decode_error',
            'Goal Candle 관측 JSON을 해석할 수 없습니다.',
          ),
        )
      }
      if (!isRecord(parsedData) || parsedData.goal_id !== result.goalId) {
        return err(
          decodeError(
            'goal_candle_decode_error',
            '요청한 Goal의 Candle 지급 상태를 확인할 수 없습니다.',
          ),
        )
      }

      return ok({
        goalId: result.goalId,
        configuration,
        ledgerState,
        held,
        data: parsedData,
      })
    }
    default: {
      const unknown: '%other' = result.__typename
      return err(
        decodeError(
          'goal_candle_decode_error',
          `알 수 없는 GoalCandleResult: ${String(unknown)}`,
        ),
      )
    }
  }
}

export async function fetchGoalCandleObservation(params: {
  readonly goalId: string
  readonly expectedBasePath: string
  readonly expectedMascRoot: string
  readonly signal?: AbortSignal
}): Promise<Result<GoalCandleObservationPayload, ApiError>> {
  const res = await fetchRelaySnapshot<GoalCandleObservationQuery>(
    goalCandleObservationQuery,
    {
      goalId: params.goalId,
      expectedBasePath: params.expectedBasePath,
      expectedMascRoot: params.expectedMascRoot,
    },
    { signal: params.signal },
  )
  if (!res.ok) return res
  return mapRelayGoalCandleObservation(res.value.goalCandle, params.goalId)
}

export function mapRelayPulseCandleDigest(
  result: PulseCandleLedgerQuery['response']['candleLedger'],
): Result<PulseCandleDigest, ApiError> {
  switch (result.__typename) {
    case 'CandleLedgerUnavailable':
      return err(ledgerUnavailableError(result.reason))
    case 'CandleLedgerReady': {
      const ledgerState = mapLedgerState(result.ledgerState)
      if (!ledgerState) {
        return err(decodeError('candle_decode_error', `알 수 없는 ledgerState: ${String(result.ledgerState)}`))
      }
      const configuration = mapConfigurationState(result.policy.configuration)
      if (!configuration) {
        return err(decodeError('candle_decode_error', `알 수 없는 policy.configuration: ${String(result.policy.configuration)}`))
      }
      const pricingMode = mapPricingMode(result.policy.pricingMode)
      if (!pricingMode) {
        return err(decodeError('candle_decode_error', `알 수 없는 policy.pricingMode: ${String(result.policy.pricingMode)}`))
      }
      const halfLifeMode = mapHalfLifeMode(result.policy.halfLife.mode)
      if (!halfLifeMode) {
        return err(decodeError('candle_decode_error', `알 수 없는 policy.halfLife.mode: ${String(result.policy.halfLife.mode)}`))
      }
      const issuedMilli = validateDecimalMilliString(result.supply.issuedMilli)
      const burnedMilli = validateDecimalMilliString(result.supply.burnedMilli)
      const circulatingMilli = validateDecimalMilliString(result.supply.circulatingMilli)
      if (!issuedMilli || !burnedMilli || !circulatingMilli) {
        return err(decodeError('candle_decode_error', 'Candle supply milli 값이 올바른 10진 문자열이 아닙니다.'))
      }
      return ok({
        ledger_state: ledgerState,
        total_events: result.totalEvents,
        policy_configuration: configuration,
        disabled_reason: asNonEmptyString(result.policy.disabledReason),
        pricing_mode: pricingMode,
        half_life_hours: result.policy.halfLife.halfLifeHours ?? null,
        issued_milli: issuedMilli,
        burned_milli: burnedMilli,
        circulating_milli: circulatingMilli,
        active_keepers: result.supply.activeKeepers,
      })
    }
    default: {
      const unknown: '%other' = result.__typename
      return err(decodeError('candle_decode_error', `알 수 없는 CandleLedgerResult: ${String(unknown)}`))
    }
  }
}

export async function fetchPulseCandleDigest(
  signal?: AbortSignal,
  limit = 20,
): Promise<Result<PulseCandleDigest, ApiError>> {
  const res = await fetchRelaySnapshot<PulseCandleLedgerQuery>(
    pulseCandleLedgerQuery,
    { limit },
    { signal },
  )
  if (!res.ok) return res
  return mapRelayPulseCandleDigest(res.value.candleLedger)
}

type KeeperRelayEvent = Extract<
  KeeperCandleLedgerQuery['response']['candleLedger'],
  { readonly __typename: 'CandleLedgerReady' }
>['recentEvents'][number]

function describeKeeperRelayEvent(ev: KeeperRelayEvent, mappedKind: string): string {
  const amount = exactUnsignedLedgerMilli(ev.amountMilli)
  switch (mappedKind) {
    case 'purchased':
      return [
        asNonEmptyString(ev.item),
        amount === null ? '가격 미확인' : `${formatObserved(formatMilliCandleObserved(amount))} C`,
        ev.equipped === true ? '착용' : null,
      ].filter(Boolean).join(' · ')
    case 'equipped':
      return [asNonEmptyString(ev.slot), asNonEmptyString(ev.choice)].filter(Boolean).join(' · ')
    default:
      return (
        asNonEmptyString(ev.item)
        ?? asNonEmptyString(ev.goalId)
        ?? (amount === null ? asNonEmptyString(ev.reason) ?? '' : `${amount} mC`)
      )
  }
}

export function mapRelayKeeperCandleLedger(
  result: KeeperCandleLedgerQuery['response']['candleLedger'],
  keeper: string,
): Result<KeeperCandleLedgerData, ApiError> {
  switch (result.__typename) {
    case 'CandleLedgerUnavailable':
      return err(ledgerUnavailableError(result.reason))
    case 'CandleLedgerReady': {
      const ledgerState = mapLedgerState(result.ledgerState)
      if (!ledgerState) {
        return err(decodeError('candle_decode_error', `알 수 없는 ledgerState: ${String(result.ledgerState)}`))
      }
      const configuration = mapConfigurationState(result.policy.configuration)
      if (!configuration) {
        return err(decodeError('candle_decode_error', `알 수 없는 policy.configuration: ${String(result.policy.configuration)}`))
      }
      const pricingMode = mapPricingMode(result.policy.pricingMode)
      if (!pricingMode) {
        return err(decodeError('candle_decode_error', `알 수 없는 policy.pricingMode: ${String(result.policy.pricingMode)}`))
      }
      const halfLifeMode = mapHalfLifeMode(result.policy.halfLife.mode)
      if (!halfLifeMode) {
        return err(decodeError('candle_decode_error', `알 수 없는 policy.halfLife.mode: ${String(result.policy.halfLife.mode)}`))
      }

      const balanceError = asNonEmptyString(result.balanceError)
      const issuedMilli = validateDecimalMilliString(result.supply.issuedMilli)
      const burnedMilli = validateDecimalMilliString(result.supply.burnedMilli)
      const circulatingMilli = validateDecimalMilliString(result.supply.circulatingMilli)
      if (!issuedMilli || !burnedMilli || !circulatingMilli) {
        return err(decodeError('candle_decode_error', 'Candle supply milli 값이 올바른 10진 문자열이 아닙니다.'))
      }

      const balRaw = result.balances.find((b) => b.keeper === keeper) ?? null
      let balance: KeeperCandleBalanceRow | null = null
      if (balRaw && !balanceError) {
        const decayedMilli = validateDecimalMilliString(balRaw.decayedMilli)
        if (!decayedMilli) {
          return err(decodeError('candle_decode_error', `Keeper ${keeper}의 decayedMilli 형식이 잘못되었습니다.`))
        }
        balance = {
          keeper: balRaw.keeper,
          balance_milli: exactUnsignedLedgerMilli(balRaw.balanceMilli),
          decayed_milli: decayedMilli,
          last_event_unix: balRaw.lastEventUnix ?? null,
          owned_items: [...balRaw.ownedItems],
        }
      }

      const recentEvents: CandleLedgerEventRow[] = []
      for (const ev of result.recentEvents) {
        const kind = mapEventKind(ev.kind)
        if (!kind) {
          return err(decodeError('candle_decode_error', `알 수 없는 Candle event kind: ${String(ev.kind)}`))
        }
        recentEvents.push({
          seq: ev.seq,
          at_unix: ev.atUnix,
          at_rfc3339: ev.atRfc3339,
          kind,
          summary: describeKeeperRelayEvent(ev, kind),
        })
      }

      return ok({
        ledger_state: ledgerState,
        total_events: result.totalEvents,
        policy_configuration: configuration,
        disabled_reason: asNonEmptyString(result.policy.disabledReason),
        pricing_mode: pricingMode,
        half_life_hours: result.policy.halfLife.halfLifeHours ?? null,
        balance_error: balanceError,
        supply: balanceError
          ? null
          : {
              issued_milli: issuedMilli,
              burned_milli: burnedMilli,
              circulating_milli: circulatingMilli,
            },
        balance,
        recent_events: recentEvents,
      })
    }
    default: {
      const unknown: '%other' = result.__typename
      return err(decodeError('candle_decode_error', `알 수 없는 CandleLedgerResult: ${String(unknown)}`))
    }
  }
}

export async function fetchKeeperCandleLedger(
  keeper: string,
  limit = 100,
  signal?: AbortSignal,
): Promise<Result<KeeperCandleLedgerData, ApiError>> {
  const res = await fetchRelaySnapshot<KeeperCandleLedgerQuery>(
    keeperCandleLedgerQuery,
    { keeper, limit },
    { signal },
  )
  if (!res.ok) return res
  return mapRelayKeeperCandleLedger(res.value.candleLedger, keeper)
}
