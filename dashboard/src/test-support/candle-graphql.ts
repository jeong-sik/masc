/**
 * Test doubles for `Query.candleLedger` and `Query.goalCandle`.
 */

export interface ParsedCandleGraphqlRequest {
  readonly op: string
  readonly vars: Record<string, unknown>
}

export function parseCandleGraphqlRequest(
  input: RequestInfo | URL,
  init?: RequestInit,
): ParsedCandleGraphqlRequest | null {
  const raw = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
  const u = new URL(raw, 'http://local')
  if (!u.pathname.endsWith('/graphql')) return null
  if (typeof init?.body === 'string' && init.body) {
    try {
      const body = JSON.parse(init.body) as { operationName?: unknown; variables?: unknown }
      return {
        op: typeof body.operationName === 'string' ? body.operationName : '',
        vars: body.variables && typeof body.variables === 'object'
          ? (body.variables as Record<string, unknown>)
          : {},
      }
    } catch {
      return { op: '', vars: {} }
    }
  }
  let vars: Record<string, unknown> = {}
  const varsRaw = u.searchParams.get('variables')
  if (varsRaw) {
    try {
      const parsed = JSON.parse(varsRaw) as unknown
      if (parsed && typeof parsed === 'object') vars = parsed as Record<string, unknown>
    } catch {
      vars = {}
    }
  }
  return { op: u.searchParams.get('operationName') ?? '', vars }
}

export function isCandleTabLedgerRead(input: RequestInfo | URL, init?: RequestInit): boolean {
  return parseCandleGraphqlRequest(input, init)?.op === 'CandleTabLedgerQuery'
}

export function isGoalCandleObservationRead(input: RequestInfo | URL, init?: RequestInit): boolean {
  return parseCandleGraphqlRequest(input, init)?.op === 'GoalCandleObservationQuery'
}

export function isPulseCandleLedgerRead(input: RequestInfo | URL, init?: RequestInit): boolean {
  return parseCandleGraphqlRequest(input, init)?.op === 'PulseCandleLedgerQuery'
}

export function isKeeperCandleLedgerRead(input: RequestInfo | URL, init?: RequestInit): boolean {
  return parseCandleGraphqlRequest(input, init)?.op === 'KeeperCandleLedgerQuery'
}

export function gqlCandleLedgerReady(
  overrides: Record<string, unknown> = {},
): { readonly candleLedger: Record<string, unknown> } {
  return {
    candleLedger: {
      __typename: 'CandleLedgerReady',
      ledgerState: 'PRESENT',
      totalEvents: 0,
      balanceError: null,
      policy: {
        configuration: 'ENABLED',
        disabledReason: null,
        pricingMode: 'SUPPLY_SCALED',
        halfLife: {
          mode: 'DECAY',
          halfLifeHours: 168,
          halfLifeSec: 604800,
        },
      },
      supply: {
        issuedMilli: '0',
        burnedMilli: '0',
        circulatingMilli: '0',
        totalSupplyMilli: '0',
        activeKeepers: 0,
      },
      balances: [],
      diagnostics: {
        unattributedCount: 0,
        backlogFencedCount: 0,
        zeroLinkedTasksGoals: 0,
        heldWindowsCount: 0,
        items: [],
      },
      recentEvents: [],
      ...overrides,
    },
  }
}

export function gqlCandleLedgerUnavailable(
  reason: string,
): { readonly candleLedger: Record<string, unknown> } {
  return {
    candleLedger: {
      __typename: 'CandleLedgerUnavailable',
      reason,
    },
  }
}

export function gqlGoalCandleObserved(
  overrides: Record<string, unknown> = {},
): { readonly goalCandle: Record<string, unknown> } {
  const goalId = typeof overrides.goalId === 'string' ? overrides.goalId : 'goal-held-1'
  const defaultObservation = {
    goal_id: goalId,
    configuration: 'enabled',
    ledger: {
      state: 'observed',
      payout: {
        state: 'held',
        origin: 'stored',
        request_id: 'request-1',
        verification_run_id: 'verification-2',
      },
    },
    execution: {
      state: 'not_observed',
      reason: 'no_complete_goal_request_index',
    },
  }
  return {
    goalCandle: {
      __typename: 'GoalCandleObserved',
      goalId,
      configuration: 'ENABLED',
      executionState: 'NOT_OBSERVED',
      executionReason: 'no_complete_goal_request_index',
      observationJson: JSON.stringify(defaultObservation),
      ledger: {
        state: 'OBSERVED',
        unavailableReason: null,
        payout: {
          state: 'HELD',
          origin: 'STORED',
          requestId: 'request-1',
          verificationRunId: 'verification-2',
        },
      },
      ...overrides,
    },
  }
}

export function gqlGoalCandleWorkspaceMismatch(
  message: string,
): { readonly goalCandle: Record<string, unknown> } {
  return {
    goalCandle: {
      __typename: 'GoalCandleWorkspaceMismatch',
      message,
    },
  }
}

export function gqlGoalCandleInvalidWorkspace(
  message: string,
): { readonly goalCandle: Record<string, unknown> } {
  return {
    goalCandle: {
      __typename: 'GoalCandleInvalidWorkspace',
      message,
    },
  }
}
